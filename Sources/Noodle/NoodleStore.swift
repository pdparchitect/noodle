// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import BrowserBridge
import ComputerBridge
import Foundation
import HubCore
import HubLink
import HubMac
import Observation
import NoodleAppletTools
import NoodleBrand
import NoodleCalendarTools
import NoodleContextFieldsTools
import NoodleCore
import NoodleHubClient
import NoodleImagesTools
import NoodleRemindersTools
import UniformTypeIdentifiers
import NoodleRuntime
import NoodletRuntime
import NoodleVoicePeer
import NoodleRuntimeSettings
import NoodleWallpaper

private struct TranscriptSnapshot: Sendable {
    let conversations: [BotConversation]
    let messages: [UUID: [ChatMessage]]
    let attachments: [UUID: [ConversationAttachment]]
    let conversationsChanged: Bool
    let messagesChanged: Bool
    let attachmentsChanged: Bool
    let revisions: [UUID: TranscriptRevision]
}

@MainActor
@Observable
final class NoodleStore {
    private(set) static var active: NoodleStore?

    enum CreationSheet: Identifiable {
        case bot
        case group

        var id: String {
            switch self {
            case .bot: return "bot"
            case .group: return "group"
            }
        }
    }

    private(set) var agents: [AgentRecord] = [] {
        didSet {
            let old = agentsByID
            agentsByID = Dictionary(agents.map { ($0.id, $0) }) { first, _ in first }
            agentRevisions.changed(from: old, to: agentsByID)
        }
    }
    @ObservationIgnored private var agentsByID: [UUID: AgentRecord] = [:]
    @ObservationIgnored private let agentRevisions = ObservedRevisions()

    /// One bot, found without going through all of them and observed on its own, as every row of the sidebar needs it.
    func agent(withID id: UUID) -> AgentRecord? {
        agentRevisions.read(id)
        return agentsByID[id]
    }
    /// Each bot's tasks here, as it keeps them through Messenger.
    private(set) var tasksByAgent: [UUID: [AgentTask]] = [:]
    /// The bots' calls held for the person's approval.
    let approvals: AgentApprovalDesk
    /// What the person shares privately with their bots.
    let privateShares: PrivateShareDesk
    private(set) var conversations: [BotConversation] = [] {
        didSet {
            let old = conversationsByID
            conversationsByID = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in Set(old.keys).union(conversationsByID.keys) where old[id] != conversationsByID[id] {
                conversationRevisions.changed(id)
                if old[id]?.archiveAt != conversationsByID[id]?.archiveAt ||
                    old[id]?.archiveWarningID != conversationsByID[id]?.archiveWarningID {
                    nextGroupArchiveCheck = .distantPast
                }
            }
        }
    }
    @ObservationIgnored private var conversationsByID: [UUID: BotConversation] = [:]
    @ObservationIgnored private let conversationRevisions = ObservedRevisions()

    /// One conversation, observed on its own: every message changes the list, but not most of its conversations.
    func conversation(withID id: UUID) -> BotConversation? {
        conversationRevisions.read(id)
        return conversationsByID[id]
    }
    /// Every conversation's messages. Reading the whole of it is observed as one value; `messages(for:)`
    /// observes only its own conversation, so a transcript is not redrawn when another conversation changes.
    private(set) var messagesByConversation: [UUID: [ChatMessage]] {
        get {
            _ = allMessagesRevision
            return messageStorage
        }
        set {
            let old = messageStorage
            messageStorage = newValue
            transcriptGeneration &+= 1
            for id in Set(old.keys).union(newValue.keys) where !Self.same(old[id], newValue[id]) {
                if let messages = newValue[id] { toolSignIns.checkAnswers(in: messages) }
                messageRevisions.changed(id)
            }
            allMessagesRevision &+= 1
        }
    }
    @ObservationIgnored private var messageStorage: [UUID: [ChatMessage]] = [:]
    @ObservationIgnored private let messageRevisions = ObservedRevisions()
    private var allMessagesRevision = 0
    private(set) var attachmentsByConversation: [UUID: [ConversationAttachment]] = [:] {
        didSet {
            transcriptGeneration &+= 1
            attachmentLookupByConversation = attachmentsByConversation.mapValues { attachments in
                Dictionary(uniqueKeysWithValues: attachments.map { ($0.id, $0) })
            }
        }
    }
    /// What is pinned in This Mac's space, and on its owner's devices in this Mac's: conversations, noodlets, computers
    /// and browsers by their IDs, in order. All shows them too until its own pins, which follow the person, are changed.
    var thisMacPins: [UUID] { thisMac.pins }
    /// How this Mac's own groups notify. Those of a joined Hub are kept there.
    private(set) var groupNotificationSettings = GroupNotificationSettings() {
        didSet { updateDockBadge() }
    }
    /// The name that mentions the person in this Mac's own groups: the Mac account's full name.
    @ObservationIgnored var ownerName: () -> String = { NSFullUserName() }
    /// The space the sidebar shows: a joined Hub's by its key, so it is kept when the Hub is left and joined again,
    /// or one the person made by its ID; nil shows All.
    private(set) var space: String? = UserDefaults.standard.string(forKey: NoodleStore.spaceKey)
    static let spaceKey = "Noodle.space"
    /// The spaces the person made, in Noodle's own folder.
    @ObservationIgnored private(set) lazy var spaceList = SpaceList(file: repository.rootURL.appendingPathComponent("spaces.json"))
    var customSpaces: [CustomSpace] { spaceList.spaces }
    /// Carries them to the person's other devices through iCloud, in builds signed for it.
    @ObservationIgnored private var spaceSync: SpaceCloudSync?

    /// A new space, starting with the bot or group it was made from.
    struct SpaceNaming: Equatable {
        var adding: UUID?
    }
    /// Which conversations are unread, and which of them have a reply that names the person, as in every app.
    private(set) var unread = ConversationUnread() {
        didSet {
            guard unread != oldValue else { return }
            unreadIDs = unread.unread
            oldValue.unread.symmetricDifference(unreadIDs).forEach(unreadRevisions.changed)
            updateDockBadge()
        }
    }
    /// The same, for `hasUnreadMessages`, which observes only its own conversation.
    @ObservationIgnored private var unreadIDs: Set<UUID> = []
    @ObservationIgnored private let unreadRevisions = ObservedRevisions()
    var unreadConversationIDs: Set<UUID> { unread.unread }
    /// What the main window shows, remembered so Noodle opens on it again next time.
    var selectedConversationID: UUID? {
        didSet {
            if selectedConversationID != oldValue { createdConversationToFocus = nil }
            if selectedConversationID != nil { libraryShown = nil }
            // The Library in its place leaves it remembered.
            if selectedConversationID != oldValue, libraryShown == nil {
                UserDefaults.standard.set(selectedConversationID?.uuidString, forKey: Self.selectionKey)
            }
        }
    }
    /// The part of the Library the main window shows in place of a conversation.
    private(set) var libraryShown: LibrarySection?
    func showLibrary(_ section: LibrarySection) {
        libraryShown = section
        selectedConversationID = nil
    }
    /// Back to the conversation it was opened over.
    func closeLibrary() {
        guard libraryShown != nil else { return }
        libraryShown = nil
        selectedConversationID = savedConversationID ?? conversations.first { !isArchived($0) }?.id
    }
    /// The one the main window was left on last time, while it is still there and not archived.
    private var savedConversationID: UUID? {
        let saved = UserDefaults.standard.string(forKey: Self.selectionKey).flatMap(UUID.init(uuidString:))
        return conversations.first { $0.id == saved && !isArchived($0) }?.id
    }
    static let selectionKey = "Noodle.selectedConversation"
    var searchText = "" {
        didSet { if searchText != oldValue { findMentions() } }
    }
    /// What was said that the search is for.
    let mentions = MentionFinder()
    /// Show All under the mentions, until the search changes.
    var showsAllMentions = false
    /// A message revealed from elsewhere, such as from a task, tinted in its conversation for a moment.
    var highlightedMessageID: UUID?
    private let draftWriter = ConversationDrafts.Writer()
    func flushDrafts() { draftWriter.flush() }
    private var drafts = ConversationDrafts()
    var draft: String {
        get { selectedConversationID.map { drafts[$0].text } ?? "" }
        set {
            guard let selectedConversationID else { return }
            setDraft(newValue, for: selectedConversationID)
        }
    }

    func draft(for conversationID: UUID) -> String {
        drafts[conversationID].text
    }

    func setDraft(_ text: String, for conversationID: UUID) {
        drafts[conversationID].text = text
        markConversationRead(conversationID)
    }

    func canSendDraft(to conversationID: UUID) -> Bool {
        drafts[conversationID].canSend
    }

    /// Empties the composer, both what was written and what was attached to it.
    func clearDraft(for conversationID: UUID) {
        drafts.clear(conversationID)
    }
    var creationSheet: CreationSheet?
    var createdConversationToFocus: UUID?
    var assignmentProblems: [UUID: String] = [:]
    /// The first launch's full-window welcome, which ends in setting up the first bot.
    var showsWelcome = false
    /// Help > Connect, in the main window as the welcome is: reaching this Mac from other devices, or sharing with other people.
    var showsConnect = false
    var selectedSettingsTab: NoodleSettingsTab = .general
    var agentBeingEdited: AgentRecord?
    var groupBeingEdited: BotConversation?
    var backgroundBeingEdited: BotConversation?
    var spaceNaming: SpaceNaming?
    var editsSpaces = false
    /// The space Edit Spaces asks about before deleting it.
    var spaceBeingDeleted: CustomSpace?
    /// Set Away…, in the main window.
    var setsAway = false
    /// The command palette, in the main window.
    var showsCommandPalette = false
    private(set) var backgrounds: [UUID: ConversationBackground] = [:]
    var errorMessage: String?
    private(set) var ownerAway: WorkspaceRepository.OwnerAway?

    func setOwnerAway(_ away: WorkspaceRepository.OwnerAway?, sync: Bool = true) {
        guard ownerAway != away else { return }
        do {
            try repository.saveOwnerAway(away)
            ownerAway = away
            if sync {
                let state = away.map { LinkOwnerAway(until: $0.until, note: $0.note) }
                Task {
                    for mirror in hubMirrors {
                        do { try await mirror.setOwnerAway(state) }
                        catch { errorMessage = error.localizedDescription }
                    }
                }
            }
            let notice = away?.notice ?? "Your person is back."
            for agent in agents where agent.archivedAt == nil && runsHere(agent.id) {
                do { try repository.appendNotice(notice, toAgent: agent.id) }
                catch { errorMessage = error.localizedDescription }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    /// A link the error alert offers beside OK, while `errorMessage` is still the message it belongs to.
    var errorLink: ErrorLink?
    /// Bots whose folders could not be loaded, such as ones made by an older version. They do not
    /// start; the others do.
    private(set) var setAsideAgents: [SetAsideAgent] = []
    @ObservationIgnored private var announcedSetAsideAgents: [SetAsideAgent] = []
    /// Calls bots on this Mac placed that ring here now, oldest first.
    var ringingCalls: [AgentCallRequest] = []
    private(set) var storageReady = false
    var pendingAttachments: [ConversationAttachment] {
        get { selectedConversationID.map { drafts[$0].attachments } ?? [] }
        set {
            guard let selectedConversationID else { return }
            drafts[selectedConversationID].attachments = newValue
        }
    }
    func pendingAttachments(for conversationID: UUID) -> [ConversationAttachment] {
        drafts[conversationID].attachments
    }
    let conversationWindows: ConversationWindowRegistry
    let activityWindows = ActivityWindows()
    @ObservationIgnored private var voiceRecorders: [UUID: AnyObject] = [:]
    /// Each conversation's last preview. Parsing Markdown is slow, and every sidebar row asks again whenever any message changes.
    @ObservationIgnored private var previewTexts: [UUID: (messageID: UUID, body: String, text: String)] = [:]

    func voiceRecorder(for conversationID: UUID) -> VoiceRecorder {
        if let recorder = voiceRecorders[conversationID] as? VoiceRecorder { return recorder }
        let recorder = VoiceRecorder(directory: repository.attachmentsDirectory(conversationID: conversationID)
            .appendingPathComponent("VoiceDraft", isDirectory: true))
        voiceRecorders[conversationID] = recorder
        return recorder
    }

    let repository: WorkspaceRepository
    @ObservationIgnored private let transcriptPositions: TranscriptPositionStore
    /// Which files of each patch the person has viewed.
    @ObservationIgnored private let patchReviewState: PatchReviewStore
    let messenger: MessengerBroker
    /// Every source of agent tools registers here; `messenger tool` reaches them through `tools`.
    let toolProviders = ToolProviderRegistry()
    let tools: ToolBridgeBroker
    /// What each bot is assigned, as the tool broker enforces it. Controllers publish into it.
    @ObservationIgnored private let toolAssignments: ToolAssignmentStore
    @ObservationIgnored private let toolHost: ToolHostServices
    @ObservationIgnored private lazy var toolExtensions = ToolExtensionDiscovery(registry: toolProviders)
    let connectionsController: ToolConnectionsController
    let toolSignIns = ToolRequestSignIns()
    let computers: ComputerController
    let browsers: BrowserController
    let calendars: EventKitController
    let reminders: EventKitController
    /// Fields sent as context from another app, and which bot may fill them until when.
    @ObservationIgnored let contextFields = ContextFieldGrants()
    let imageGeneration: ImageGenerationController
    let applets: AppletController
    let harnessProfiles: HarnessProfilesController
    let runtime: AgentRuntimeCoordinator
    let usage: UsageHistory
    let storage: StorageUsage
    /// The bots here given a spending budget, and those that used it up.
    let budgets: BotBudgets
    /// The Noodle Hubs this Mac joined.
    let hubs: HubMemberships
    /// This Mac serving its owner's devices, as a Noodle Hub of its own.
    let thisMac: ThisMacHub
    /// An invitation opened from a link, waiting in Settings > Hub to be joined.
    var pendingHubInvitation: String?
    /// This Mac's copy of the bots it keeps on each joined Hub.
    private(set) var hubMirrors: [HubMirror] = []
    private var hubSpaceOrder = HubSpaceOrder(stored: UserDefaults.standard.string(forKey: HubSpaceOrder.key) ?? "")
    /// Live views of what Hub bots' links point at.
    @ObservationIgnored let surfacePanels = HubSurfacePanels()
    /// Patches open for review.
    @ObservationIgnored let attachmentWindows = AttachmentWindows()
    /// Noodlets opened from conversations, annotated in place from Noodle Applet.
    @ObservationIgnored let noodletAnnotations: NoodletAnnotations
    @ObservationIgnored private let noodletOverlay = NoodletAnnotationOverlay()
    @ObservationIgnored private var hubMirrorTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private let botWidgets = BotWidgetPublisher()
    @ObservationIgnored private let spotlight = SpotlightPublisher()
    let harnessSetup: HarnessSetupController
    let connectsServices: Bool
    private var transcriptRefreshTask: Task<Void, Never>?
    /// Whether startAgents ran, so bots let go of their budget hold start again by themselves.
    private var agentsStarted = false
    @ObservationIgnored private var answeringTools: [UUID: ToolRequest] = [:]
    private var harnessUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var hubActivityObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var hubWakeObserver: NSObjectProtocol?
    private var hubCheckInTask: Task<Void, Never>?
    @ObservationIgnored private var organisationObserver: NSObjectProtocol?
    @ObservationIgnored private var transcriptGeneration: UInt = 0
    private var attachmentLookupByConversation: [UUID: [UUID: ConversationAttachment]] = [:]
    @ObservationIgnored private var transcriptRevisions: [UUID: TranscriptRevision] = [:]
    private let sharedInbox = SharedInboxDelivery()

    init(repository: WorkspaceRepository? = nil, runtime: AgentRuntimeCoordinator? = nil, connectsServices: Bool = true) {
        self.connectsServices = connectsServices
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        if let repository {
            self.repository = repository
        } else {
            let bundledMessenger = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/messenger")
            self.repository = WorkspaceRepository(
                rootURL: HarnessStorage.dataRoot(applicationSupport: applicationSupport),
                launcherExecutableURL: FileManager.default.isExecutableFile(atPath: bundledMessenger.path)
                    ? bundledMessenger
                    : Bundle.main.executableURL,
                handlesToolRequests: true
            )

        }
        if let runtime {
            self.runtime = runtime
        } else {
            var environment = ProcessInfo.processInfo.environment
            #if NOODLE_DEV_HOOKS
            // A rehearsal also hides harnesses installed outside the home it gives them.
            if Rehearsal.folder(in: applicationSupport) != nil {
                environment["NOODLE_SIMULATE_NO_HARNESSES"] = "1"
            }
            #endif
            // Only the app's own storage holds harnesses the Agent Host will trust.
            let discovery = HarnessDiscovery(managedHarnesses: repository == nil ? self.repository.managedHarnesses : nil,
                                             environment: environment)
            discovery.removeSupersededManagedHarnesses()
            self.runtime = AgentRuntimeCoordinator(discovery: discovery, harnesses: HarnessSelection(defaults: .standard))
        }
        self.runtime.remoteModels = RemoteModelAccountStore(repository: self.repository.rootURL)
        self.runtime.harnessProfiles = self.repository.harnessProfiles
        usage = UsageHistory(url: self.repository.rootURL.appendingPathComponent("usage.sqlite"))
        budgets = BotBudgets(usage: usage)
        storage = StorageUsage(dataRoot: self.repository.rootURL, applicationSupport: applicationSupport,
                               library: applicationSupport.deletingLastPathComponent())
        self.runtime.onUsage = { [usage, budgets] sample in
            usage.record(sample)
            budgets.check()
        }
        self.runtime.recordedUsage = { [usage] in usage.recorded(session: $0) }
        hubs = HubMemberships(directory: self.repository.rootURL.appendingPathComponent("Hubs", isDirectory: true),
                              deviceName: Host.current().localizedName ?? "Mac")
        harnessSetup = HarnessSetupController(versionChecker: HarnessVersionChecker(),
            installer: repository == nil ? ManagedHarnessInstaller(store: self.repository.managedHarnesses) : nil,
            profiles: self.repository.harnessProfiles)
        harnessSetup.subscriptionUsage = self.runtime.subscriptionUsage

        transcriptPositions = TranscriptPositionStore(fileURL: self.repository.rootURL.appendingPathComponent("scroll-positions.json"))
        patchReviewState = PatchReviewStore(fileURL: self.repository.rootURL.appendingPathComponent("patch-reviews.json"))
        conversationWindows = ConversationWindowRegistry(fileURL: self.repository.rootURL.appendingPathComponent("conversation-windows.json"))
        messenger = MessengerBroker(repository: self.repository)
        let toolAssignments = ToolAssignmentStore()
        self.toolAssignments = toolAssignments
        // The broker exists before the controllers, so revocations reach them through this box.
        let revocations = ToolRevocations()
        let approvals = AgentApprovalDesk()
        self.approvals = approvals
        privateShares = PrivateShareDesk(PrivateShares(repository: self.repository,
                                                       key: repository == nil ? PrivateShares.keychainKey() : PrivateShares.temporaryKey()))
        let toolHost = ToolHostServices.repository(self.repository, revoked: { revocations.handle($0, $1, $2) },
                                                   approvalsChanged: { id in Task { @MainActor in approvals.reload(agent: id) } },
                                                   grants: approvals.grants) {
            toolAssignments.assignments(for: $0)
        }
        self.toolHost = toolHost
        tools = ToolBridgeBroker(registry: toolProviders, host: toolHost) { toolAssignments.assignments(for: $0) }
        connectionsController = ToolConnectionsController(repository: self.repository, runsHere: self.runtime.runsHere)
        connectionsController.toolRegistry = toolProviders
        connectionsController.refreshSkills = { [tools] in await tools.synchronizeSkills().value }
        computers = ComputerController(repository: self.repository)
        computers.onAssignmentsChange = { [toolAssignments, tools] assigned in
            toolAssignments.replace("computer", with: assigned)
            tools.synchronizeSkills()
        }
        computers.onIdle = { [runtime = self.runtime, repository = self.repository] notices in
            for notice in notices { if let agent = notice.agentID { runtime.wake(agent, note: notice.note, repository: repository) } }
        }
        revocations.handler = { [computers] kind, id, agent in
            guard kind == "computer", let computer = UUID(uuidString: id) else { return }
            Task { @MainActor in computers.revoke(computer: computer, agent: agent) }
        }
        browsers = BrowserController(repository: self.repository)
        browsers.onAssignmentsChange = { [toolAssignments, tools] assigned in
            toolAssignments.replace("browser", with: assigned)
            tools.synchronizeSkills()
        }
        browsers.onIdle = { [runtime = self.runtime, repository = self.repository] notices in
            for notice in notices { runtime.wake(notice.agentID, note: notice.note, repository: repository) }
        }
        // Calendar and Reminders are the providers Noodle hosts itself: macOS grants this
        // access to the app the person sees, never to a tool extension. See Tools/AGENTS.md.
        let calendarStore = EventKitCalendarStore(), reminderStore = EventKitReminderStore()
        calendars = EventKitController(repository: self.repository, kind: .calendar) { try await calendarStore.calendars() }
        reminders = EventKitController(repository: self.repository, kind: .reminderList) { try await reminderStore.lists() }
        for controller in [calendars, reminders] {
            controller.onAssignmentsChange = { [toolAssignments, tools, kind = controller.kind] assigned in
                toolAssignments.replace(kind.rawValue, with: assigned)
                tools.synchronizeSkills()
            }
        }
        try? toolProviders.register(CalendarToolProvider(store: calendarStore))
        try? toolProviders.register(ReminderToolProvider(store: reminderStore))
        try? toolProviders.register(ContextFieldsToolProvider(grants: contextFields))
        // Built in because it reads the models in Noodle's own storage and runs them in the Apple helper.
        imageGeneration = ImageGenerationController(repository: self.repository)
        imageGeneration.onAssignmentsChange = { [toolAssignments, tools] assigned in
            toolAssignments.replace(ImageGenerationSettings.kind, with: assigned)
            tools.synchronizeSkills()
        }
        let imageHelper = ImageGenerationHelper(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NoodleAppleAgent"))
        try? toolProviders.register(ImageToolProvider(library: { [root = self.repository.rootURL] in ImageLibrary.load(root: root) },
                                                      generate: { try await imageHelper.png($0) }))
        applets = AppletController()
        applets.onGrantsChange = { [toolAssignments, tools] granted in
            toolAssignments.replace(AppletToolGrant.kind, with: granted)
            tools.synchronizeSkills()
        }
        try? toolProviders.register(AppletToolProvider { [applets] in try await applets.tool($0) })
        self.runtime.onStopTurn = { [weak applets] in applets?.cancelPermissions(for: $0) }
        applets.onIdle = { [runtime = self.runtime, repository = self.repository] notices in
            for notice in notices { runtime.wake(notice.agentID, note: notice.note, repository: repository) }
        }
        noodletAnnotations = NoodletAnnotations(applets: applets)
        harnessProfiles = HarnessProfilesController(store: self.repository.harnessProfiles)
        harnessProfiles.subscriptionUsage = self.runtime.subscriptionUsage
        thisMac = ThisMacHub(repository: self.repository, runtime: self.runtime, applets: applets, profiles: harnessProfiles,
                             service: connectionsController.service)
        drafts = ConversationDrafts(repository: self.repository, writer: draftWriter)
        draftWriter.failed = { [weak self] in self?.errorMessage = "A conversation draft could not be saved." }
        if let notice = drafts.notice { errorMessage = notice }
        thisMac.imageGeneration = imageGeneration
        // Before any bot starts, so bots on a Hub never run here.
        refreshHubMirrors()
        reload()
        // A device made, changed or deleted one of this Mac's bots.
        messenger.onAgentChanged = { [weak self] id in Task { @MainActor in self?.reloadStatus(of: id) } }
        messenger.onWakesChanged = { [weak self] id in
            Task { @MainActor in guard let self else { return }; self.runtime.refreshWakes(for: id, repository: self.repository) }
        }
        messenger.onCallRequested = { [weak self] id in Task { @MainActor in self?.ringCall(of: id) } }
        messenger.onTasksChanged = { [weak self] id in
            // Devices this Mac serves list its bots again to see the change.
            Task { @MainActor in
                guard let self else { return }
                self.reloadTasks(of: id)
                self.runtime.recordFinishedTasks(of: id, repository: self.repository)
                self.thisMac.hub?.bots.tasksChanged(of: id)
            }
        }
        messenger.onApprovalsChanged = { id in Task { @MainActor in approvals.reload(agent: id) } }
        messenger.noodletHasPreview = { [applets] url in await applets.hasPreview(url) }
        messenger.awsCredentials = { [runtime = self.runtime, repository = self.repository] id in await runtime.bedrockCredentials(for: id, repository: repository) }
        messenger.onGroupMembersChanged = { [weak self] before, after, _ in
            Task { @MainActor in
                do { try self?.groupEdited(from: before, to: after) } catch { self?.errorMessage = error.localizedDescription }
            }
        }
        connectApprovals()
        connectPrivateShares()
        connectionsController.onAssignmentsChange = { [weak self, toolAssignments, tools] granted in
            toolAssignments.replace(ConnectionToolProvider.grantKind, with: granted)
            let refreshed = tools.synchronizeSkills()
            // Assignment may be under the request lock. Reconcile only after returning.
            Task { @MainActor [weak self] in
                await refreshed.value
                await self?.reconcileToolRequests()
            }
        }
        thisMac.onBotsEdited = { [weak self] in
            guard let self else { return }
            self.reload()
            // One made in Noodle Terminal comes without an icon.
            if self.connectsServices { self.giveFaces() }
        }
        // A call from a bot here was answered, declined or missed on the owner's phone.
        thisMac.onCallStopped = { [weak self] in self?.stopRinging($0) }
        noodletAnnotations.present = { [weak self] capture in
            self?.noodletOverlay.present(capture) { note, content, source, raw in
                try self?.saveConversationAnnotation(note, content: content, source: source, sourceData: raw)
            }
        }
        thisMac.onRead = { [weak self] in self?.readElsewhere($0, upTo: $1) }
        thisMac.onBackgroundChanged = { [weak self] in self?.reloadBackground(of: $0) }
        // A device changed this Mac's tools, computers or browsers, in the files these controllers keep.
        thisMac.onToolsEdited = { [weak self] in self?.reloadToolsEditedElsewhere() }
        thisMac.onNotificationsEdited = { [weak self] in self?.reloadMutes() }
        // The owner's phone shares this Mac's bots through the Hubs it joined.
        thisMac.hubSharing = { [weak self] id in await self?.hubSharing(ofAgent: id) ?? [] }
        thisMac.shareOnHub = { [weak self] id, hub, people in
            guard let self else { return [] }
            try await self.share(agentID: id, onHub: hub, with: people)
            return await self.hubSharing(ofAgent: id)
        }
        self.runtime.onSignInRequired = { [weak self] id in
            guard let self, self.connectsServices, let agent = self.agents.first(where: { $0.id == id }) else { return }
            let conversation = self.conversations.first { $0.kind == .direct && $0.participantIDs == [id] }
            AgentNotifications.postSignInRequired(for: agent, conversationID: conversation?.id)
        }
        self.runtime.onPaused = { [weak self] id in
            guard let self, self.connectsServices, let agent = self.agents.first(where: { $0.id == id }) else { return }
            let snapshot = self.runtime.snapshot(for: id)
            guard let summary = snapshot.pauseSummary else { return }
            let conversation = self.conversations.first { $0.kind == .direct && $0.participantIDs == [id] }
            AgentNotifications.postPaused(agent, summary: summary, detail: snapshot.detail, conversationID: conversation?.id)
        }
        self.runtime.onHarnessSwitch = { [weak self] id, line in self?.postHarnessSwitch(line, agentID: id) }
        self.runtime.onAccessChanged = { agent, before, after in AccessLog.accessChanged(agent, from: before, to: after) }
        self.runtime.connectSignIns(setup: harnessSetup, profiles: harnessProfiles, repository: self.repository) { [weak self] in
            self?.agents ?? []
        }
        spaceList.firstPins = { [weak self] in self.map { store in store.thisMacPins.map { store.spaceMember(for: $0) } } ?? [] }
        if connectsServices {
            spaceSync = SpaceCloudSync.ifEntitled(list: spaceList, stateFile: self.repository.rootURL.appendingPathComponent("spaces-sync.json"))
        }
        // Every Hub request goes only to addresses the organisation allows.
        HubPairing.allowsEndpoint = { Organisation.allows(.hubConnections) && Organisation.allows(.hubAddress($0.host)) }
        HubPairing.refusal = "Your organisation doesn't allow this Noodle Hub."
        organisationObserver = NotificationCenter.default.addObserver(forName: Organisation.didChangeNotification, object: nil,
                                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyOrganisationPolicy() }
        }
        Self.active = self
    }

    /// Puts a changed organisation policy in force at once, keeping everything for when it allows it again.
    private func applyOrganisationPolicy() {
        if agentsStarted { runtime.reconcile(agents: agents, repository: repository, immediately: true) }
        connectionsController.applyOrganisationPolicy()
        tools.synchronizeSkills()
        Task { await thisMac.applyOrganisationPolicy() }
        // Open streams to joined Hubs end, and follow again through the policy: a Hub it blocks stays disconnected.
        for task in hubMirrorTasks.values { task.cancel() }
        hubMirrorTasks = [:]
        for pairing in hubs.hubs { pairing.reconnect() }
        refreshHubMirrors()
    }

    /// The Mac hears of iCloud changes only when it asks, so it asks whenever Noodle comes to the front.
    func fetchSpaces() {
        guard let spaceSync else { return }
        Task { await spaceSync.fetch() }
    }

    var selectedConversation: BotConversation? {
        selectedConversationID.flatMap(conversation(withID:))
    }

    var canCreateBot: Bool {
        storageReady && (!runtime.availableInstallations.isEmpty || hubs.hubs.contains { $0.status?.harnesses.isEmpty == false })
    }

    /// The welcome, once, for someone with no bots yet. Afterwards the empty window and Help > Welcome offer it.
    func offerFirstBotSetup(defaults: UserDefaults = .standard) {
        guard storageReady, agents.isEmpty, !defaults.bool(forKey: FirstBotSetup.dismissedKey) else { return }
        showsWelcome = true
    }

    /// Help > Welcome: the welcome again, bots or not.
    func showWelcome() {
        showsConnect = false
        showsWelcome = true
    }

    func showConnect() {
        showsWelcome = false
        showsConnect = true
    }

    /// Connecting to this Mac is set up in Settings > Hub.
    func connectThisMac() {
        showsConnect = false
        selectedSettingsTab = .hub
    }

    func finishFirstBotSetup(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: FirstBotSetup.dismissedKey)
        showsWelcome = false
    }

    func showNewBot() {
        guard canCreateBot else { return }
        creationSheet = .bot
    }

    private var spaces: Spaces {
        Spaces(stored: space, here: ("this-mac", "This Mac", thisMac.key),
               hubs: hubMirrors.map { (Self.spaceKey(of: $0), $0.pairing.hub?.name ?? "Noodle Hub") },
               order: hubSpaceOrder, custom: customSpaces)
    }

    func mirror(withSpaceKey key: String) -> HubMirror? {
        hubMirrors.first { Self.spaceKey(of: $0) == key }
    }

    var spaceMirror: HubMirror? {
        guard case .hub(let key) = shownSpace else { return nil }
        return mirror(withSpaceKey: key)
    }

    var shownCustomSpace: CustomSpace? { spaces.shownCustom }
    var isShowingAll: Bool { shownSpace == .all }
    var showsThisMac: Bool { shownSpace == .here }

    func showThisMac() { show(.here) }

    func showSpace(_ mirror: HubMirror?) {
        setSpace(mirror.flatMap(Self.spaceKey(of:)))
    }

    func showSpace(custom id: UUID) { show(.custom(id)) }

    typealias SpaceChoice = Spaces.Choice
    var spaceChoices: [(choice: SpaceChoice, title: String)] { spaces.choices }
    var shownSpace: SpaceChoice { spaces.shown }

    func show(_ choice: SpaceChoice) { setSpace(spaces.stored(choice)) }

    private func setSpace(_ space: String?) {
        self.space = space
        UserDefaults.standard.set(space, forKey: Self.spaceKey)
    }

    private static func spaceKey(of mirror: HubMirror) -> String? { mirror.pairing.hub?.key.spaceKey }

    /// The joined Hubs in the order the person put their spaces in, after All.
    var spaceMirrors: [HubMirror] {
        hubSpaceOrder.sorted(hubMirrors) { Self.spaceKey(of: $0) ?? $0.pairing.directory.path }
    }

    func moveHubSpaces(fromOffsets source: IndexSet, toOffset destination: Int) {
        hubSpaceOrder.move(spaceMirrors.map { Self.spaceKey(of: $0) ?? $0.pairing.directory.path },
                           fromOffsets: source, toOffset: destination)
        UserDefaults.standard.set(hubSpaceOrder.stored, forKey: HubSpaceOrder.key)
    }

    /// Makes a space and shows it.
    @discardableResult
    func addSpace(named name: String) -> CustomSpace? {
        guard let created = changeSpaces({ try spaceList.add(named: name) }) else { return nil }
        showSpace(custom: created.id)
        return created
    }

    func renameSpace(_ id: UUID, to name: String) {
        changeSpaces { try spaceList.rename(id, to: name) }
    }

    func moveSpaces(fromOffsets source: IndexSet, toOffset destination: Int) {
        changeSpaces { try spaceList.move(fromOffsets: source, toOffset: destination) }
    }

    /// Deleting asks first, so one click can't lose a space.
    func askToDeleteSpace(_ id: UUID) {
        spaceBeingDeleted = spaceList.space(id)
    }

    func confirmSpaceDeletion() {
        guard let space = spaceBeingDeleted else { return }
        spaceBeingDeleted = nil
        deleteSpace(space.id)
    }

    /// Only the space goes; its bots and groups stay where they are.
    func deleteSpace(_ id: UUID) {
        changeSpaces { try spaceList.delete(id) }
        if isShowingAll { setSpace(nil) }
    }

    func isMember(_ conversationID: UUID, of spaceID: UUID) -> Bool {
        spaceList.space(spaceID).flatMap { heldMember(for: conversationID, in: $0) } != nil
    }

    func setMember(_ isMember: Bool, of spaceID: UUID, conversationID: UUID) {
        guard let space = spaceList.space(spaceID) else { return }
        let held = heldMember(for: conversationID, in: space)
        guard isMember != (held != nil) else { return }
        changeSpaces { try spaceList.setMember(isMember, held ?? spaceMember(for: conversationID), of: spaceID) }
    }

    @discardableResult
    private func changeSpaces<T>(_ change: () throws -> T) -> T? {
        do { return try change() } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// A bot or group made while a space the person made is shown joins it, so it shows there.
    private func joinShownSpace(_ conversationID: UUID?) {
        guard let conversationID, let space = shownCustomSpace else { return }
        setMember(true, of: space.id, conversationID: conversationID)
    }

    /// A Hub's bots and groups by the Hub's key and their conversation there, so the person's other devices find them too.
    private func spaceMember(for conversationID: UUID) -> CustomSpace.Member { named(pin(ofConversation: conversationID)) }

    /// How a conversation is named among the shown pins; this Mac's own, like its noodlets, computers and browsers, by no Hub.
    private func pin(ofConversation id: UUID) -> CustomSpace.Member {
        if let mirror = hubMirror(forConversation: id), let key = Self.spaceKey(of: mirror), let remote = mirror.remoteConversation(local: id) {
            return CustomSpace.Member(hub: key, id: remote)
        }
        return CustomSpace.Member(hub: nil, id: id)
    }

    /// The same as the person's other devices know it: this Mac's own by its key, once it has one.
    private func named(_ pin: CustomSpace.Member) -> CustomSpace.Member { CustomSpace.Member(hub: pin.hub ?? thisMac.key, id: pin.id) }

    /// The member a space holds for the conversation, however it was named: this Mac's own may be named by
    /// this Mac's key or, from before it served any device, by none.
    private func heldMember(for conversationID: UUID, in space: CustomSpace) -> CustomSpace.Member? {
        spaces.heldMember(for: conversationID, in: space, resolve: resolveConversation)
    }

    private func resolveConversation(hub: String?, conversation: UUID) -> UUID? {
        guard let hub else { return conversation }
        return mirror(withSpaceKey: hub)?.localConversation(remote: conversation)
    }

    /// The harness New Bot starts on: in a Hub's space, the first that Hub lends, so the bot shows there.
    /// Nil in All, for one on this Mac. Either way the person can choose another.
    var spaceHarnessIdentifier: String? {
        guard let pairing = spaceMirror?.pairing, let hub = pairing.hub, let lent = pairing.status?.harnesses.first else { return nil }
        return HubHarnessChoice(hub: hub.key, provider: lent.provider, profile: lent.profile).identifier
    }

    /// Where New Group starts: the Hub whose space is shown, unless it starts with bots that are not that Hub's.
    func groupCreationHub(participantIDs: Set<UUID>) -> HubMirror? {
        guard let mirror = spaceMirror, participantIDs.isSubset(of: mirror.localAgentIDs) else { return nil }
        return mirror
    }

    /// The space whose own pins are shown: All or one the person made. A Hub keeps its space's pins, for every device,
    /// and This Mac's are this Mac's.
    private var pinSpace: CustomSpace? { isShowingAll ? spaceList.space(CustomSpace.allID) : shownCustomSpace }

    private var shownPins: [CustomSpace.Member] {
        if let space = pinSpace { return spaces.pins(in: space, resolve: CustomSpace.Member.init) }
        if let mirror = spaceMirror { return mirror.pins.map { CustomSpace.Member(hub: Self.spaceKey(of: mirror), id: $0) } }
        return thisMacPins.map { CustomSpace.Member(hub: nil, id: $0) }
    }

    /// The conversations pinned in All, whatever the space shown.
    var allPinnedConversationIDs: [UUID] {
        let known = Set(conversations.map(\.id))
        return spaceList.space(CustomSpace.allID).map { spaces.pins(in: $0, resolve: resolveConversation).filter(known.contains) } ?? []
    }

    /// Whether a noodlet of this Mac's may be pinned, which only Noodle Applet's list can show.
    var pinsMayHoldNoodlets: Bool {
        shownPins.contains { pin in
            pin.hub == nil && conversation(withID: pin.id) == nil && !computers.registry.computers.contains { $0.id == pin.id }
                && !browsers.registry.browsers.contains { $0.id == pin.id }
        }
    }

    /// The conversations the shown space holds; nil in All.
    private var shownSpaceConversationIDs: Set<UUID>? {
        spaces.conversationIDs(all: conversations.map(\.id), onHubs: hubMirrors.flatMap(\.localConversationIDs),
                               onHub: { mirror(withSpaceKey: $0)?.localConversationIDs ?? [] },
                               resolve: resolveConversation)
    }

    /// Whether the shown space holds the conversation; All holds every one.
    func spaceHolds(_ conversationID: UUID) -> Bool {
        shownSpaceConversationIDs?.contains(conversationID) != false
    }

    /// Whether the shown space holds a bot's call that waits for the person, as it does a task: when it holds the
    /// call's conversation. All holds every one.
    func spaceHoldsCall(_ approval: AgentApproval, of agentID: UUID) -> Bool {
        guard let space = shownSpaceConversationIDs else { return true }
        return approval.conversationID(in: conversations, agentID: agentID).map { space.contains($0) } ?? false
    }

    /// The bots and groups the sidebar lists: those of the shown space that are not archived.
    var filteredConversations: [BotConversation] {
        let space = shownSpaceConversationIDs
        return conversations.filter { !isArchived($0) && space?.contains($0.id) != false }
    }

    /// What the shown space holds of the Library.
    var library: [LibraryListing] {
        let held = shownSpaceConversationIDs
        return spaces.library(everyLibraryListing, bots: Set(conversations.filter { held?.contains($0.id) != false }.flatMap(\.participantIDs)))
    }

    /// The noodlets, computers and browsers on this Mac and on its Hubs.
    var everyLibraryListing: [LibraryListing] {
        func assigned(_ agents: [String: Set<UUID>], _ id: UUID) -> Set<UUID> {
            Set(agents.compactMap { $0.value.contains(id) ? UUID(uuidString: $0.key) : nil })
        }
        var items = applets.noodlets.compactMap { item in
            item.noodletID.map {
                let bot = item.bot.flatMap(UUID.init(uuidString:))
                return LibraryListing(id: $0, kind: .noodlet, title: item.title, detail: bot.flatMap { id in agents.first { $0.id == id }?.displayName },
                                      category: item.manifest?.category, isGame: item.manifest?.legacyIsGame == true,
                                      hasControls: item.manifest?.controls != nil, isPrivate: item.manifest?.isPrivate == true,
                                      bots: bot.map { [$0] } ?? [], openedAt: item.openedAt)
            }
        }
        // Those a Hub on this Mac keeps are its people's, listed by the Hub.
        items += computers.registry.computers.filter { $0.hub != true && $0.owner == nil }.map {
            LibraryListing(id: $0.id, kind: .computer, title: $0.name, detail: $0.state.capitalized, bots: assigned(computers.registry.agents, $0.id))
        }
        items += browsers.registry.browsers.filter { $0.hub != true && $0.owner == nil }.map {
            LibraryListing(id: $0.id, kind: .browser, title: $0.name, bots: assigned(browsers.registry.agents, $0.id))
        }
        for mirror in hubMirrors {
            items += mirror.library.listings(computers: mirror.computers, browsers: mirror.browsers) { mirror.localAgentID(remote: $0) }
        }
        return items
    }

    /// Opens something from the Library, in the app it runs in or, on a Hub, live.
    func open(_ item: LibraryListing) async throws {
        if let hub = item.hub {
            guard let mirror = mirror(withSpaceKey: hub) else { return }
            switch item.kind {
            case .noodlet: surfacePanels.open(HubSurfaceTarget(.noodlet(item.id), hub: hub, title: item.title), store: self)
            case .browser: surfacePanels.open(HubSurfaceTarget(.browser(item.id), hub: hub, title: item.title), store: self)
            case .computer: surfacePanels.open(computer: item.id, on: mirror, title: item.title, store: self)
            }
            return
        }
        switch item.kind {
        case .noodlet: try await noodletAnnotations.open(NoodletLink.url(for: item.id), from: nil, region: nil, selection: nil)
        case .browser: try await browsers.open(BrowserLink.url(browser: item.id, tab: nil))
        case .computer: try await computers.open(ComputerLink.url(computer: item.id, terminal: nil, view: nil))
        }
    }

    /// What the sidebar shows while searching, whatever its style: bots, groups and the Library by name, then each message
    /// that says the term.
    struct SidebarSearch {
        var bots: [BotConversation] = []
        var groups: [BotConversation] = []
        /// Noodlets, computers and browsers, each kind under its title.
        var library: [(title: String, items: [LibraryListing])] = []
        var mentions: [LinkMessageMatch] = []
        /// How many more mentions Show All would list.
        var hiddenMentions = 0
        var isFindingMentions = false

        var isEmpty: Bool { bots.isEmpty && groups.isEmpty && library.isEmpty && mentions.isEmpty && !isFindingMentions }
    }

    /// Nil while nothing is searched for.
    var sidebarSearch: SidebarSearch? {
        guard let search = ConversationSearch(searchText) else { return nil }
        let listed = filteredConversations.sorted { lastMessageDate(of: $0) > lastMessageDate(of: $1) }
        let byID = Dictionary(uniqueKeysWithValues: listed.map { ($0.id, $0) })
        let sections = search.sections(listed.map { conversation in
            ConversationSearch.Candidate(id: conversation.id, isGroup: conversation.kind == .group, name: title(for: conversation),
                about: publicDescription(for: conversation),
                members: conversation.kind == .group ? participants(for: conversation).map(\.displayName) : [])
        })
        var result = SidebarSearch(bots: sections.bots.compactMap { byID[$0] }, groups: sections.groups.compactMap { byID[$0] })
        result.library = LibrarySection.found(search, in: library)
        guard let found = mentions.matches(for: search) else {
            result.isFindingMentions = true
            return result
        }
        let mentions = found.filter { byID[$0.conversationID] != nil }
        let besideNames = listed.contains { search.matches(title(for: $0)) }
        (result.mentions, result.hiddenMentions) = search.shown(mentions, besideNames: besideNames, showingAll: showsAllMentions)
        return result
    }

    /// Searches what was said in the listed bots and groups.
    private func findMentions() {
        showsAllMentions = false
        mentions.find(ConversationSearch(searchText), in: filteredConversations.map { (id: $0.id, messages: messages(for: $0)) })
    }

    /// Something pinned: a bot or group, or something from the Library.
    struct Pinned: Identifiable {
        enum Content { case conversation(BotConversation), library(LibraryListing) }
        let id: CustomSpace.Member
        let content: Content

        var conversation: BotConversation? { if case .conversation(let conversation) = content { conversation } else { nil } }
    }

    struct SidebarSections {
        var unread: [BotConversation], pinned: [Pinned], bots: [BotConversation], groups: [BotConversation]
        /// Out of the way at the end, while the person hides them.
        var suspended: [BotConversation] = []
    }

    /// Pins always sit on top, in their order, whatever the order; the rest come
    /// newest message first. An Unread section takes the unread ones out of the others until they are read.
    func sidebarSections(_ order: ConversationOrder, hidesSuspended: Bool = false) -> SidebarSections {
        let suspended = hidesSuspended ? filteredConversations.filter { hidesAsSuspended($0) } : []
        let hidden = Set(suspended.map(\.id))
        let listed = filteredConversations.filter { !hidden.contains($0.id) }, byID = Dictionary(listed.map { ($0.id, $0) }) { first, _ in first }
        // The Library is asked only for pins that are no conversation.
        var listings: [CustomSpace.Member: LibraryListing]?
        let pinned = shownPins.compactMap { pin -> Pinned? in
            let local = pin.hub == nil ? pin.id : pin.hub.flatMap { mirror(withSpaceKey: $0) }?.localConversation(remote: pin.id)
            if let conversation = local.flatMap({ byID[$0] }) { return Pinned(id: pin, content: .conversation(conversation)) }
            let known = listings ?? Dictionary(library.map { ($0.pin, $0) }) { first, _ in first }
            listings = known
            return known[pin].map { Pinned(id: pin, content: .library($0)) }
        }
        let sections = order.sections(listed, pinned: pinned.compactMap { $0.conversation?.id }, lastActivity: lastMessageDate(of:),
                                      isUnread: { self.countsAsUnread($0) })
        return SidebarSections(
            unread: sections.unread,
            pinned: pinned,
            bots: sections.rest.filter { $0.kind == .direct },
            groups: sections.rest.filter { $0.kind == .group },
            suspended: suspended.sorted { lastMessageDate(of: $0) > lastMessageDate(of: $1) }
        )
    }

    /// A new message brings one back, also in a muted group.
    private func hidesAsSuspended(_ conversation: BotConversation) -> Bool {
        let suspended = SuspendedChats.allSuspended(participants(for: conversation), expected: conversation.participantIDs.count,
                                                    archived: { $0.archivedAt != nil }, indefinitely: \.isSuspendedIndefinitely)
        return SuspendedChats.hides(suspended, enabled: true, unread: hasUnreadMessages(in: conversation))
    }

    /// The minute it is. What a row says can depend on the time alone, such as a time that becomes a date at midnight or
    /// "Suspended until 14:20", so reading this works it out again each minute.
    private(set) var minute = 0

    func noteTime(_ now: Date = Date()) {
        let current = Int(now.timeIntervalSince1970 / 60)
        if minute != current { minute = current }
    }

    func lastMessageDate(of conversation: BotConversation) -> Date {
        conversation.lastMessageDate(in: messages(in: conversation.id))
    }

    var pinned: [Pinned] { sidebarSections(.standard).pinned }
    var pinnedConversations: [BotConversation] { pinned.compactMap(\.conversation) }
    var directConversations: [BotConversation] { sidebarSections(.standard).bots }
    var groupConversations: [BotConversation] { sidebarSections(.standard).groups }

    func isPinned(_ conversationID: UUID) -> Bool { isPinned(pin(ofConversation: conversationID)) }
    func isPinned(_ pin: CustomSpace.Member) -> Bool { shownPins.contains(pin) }

    func setPinned(_ pinned: Bool, conversationID: UUID) { setPinned(pinned, pin(ofConversation: conversationID)) }

    /// Pins in the shown space, last.
    func setPinned(_ pinned: Bool, _ pin: CustomSpace.Member) {
        guard pinned != isPinned(pin) else { return }
        if let space = pinSpace {
            let held = spaces.heldPin(for: pin, in: space, resolve: CustomSpace.Member.init)
                ?? spaces.heldMember(for: pin, in: space, resolve: CustomSpace.Member.init) ?? named(pin)
            changeSpaces { try spaceList.setPinned(pinned, held, in: space.id) }
        } else if let mirror = spaceMirror {
            Task {
                do { try await mirror.setPinned(pinned, pin.id) }
                catch { errorMessage = error.localizedDescription }
            }
        } else {
            changeSpaces { try thisMac.setPinned(pinned, pin.id) }
        }
    }

    /// Puts the pins the sidebar shows in this order, in the shown space's own.
    func arrangePins(_ shown: [CustomSpace.Member]) {
        guard shown != pinned.map(\.id) else { return }
        if let space = pinSpace {
            let held = shown.compactMap { spaces.heldPin(for: $0, in: space, resolve: CustomSpace.Member.init) }
            changeSpaces { try spaceList.arrangePins(held, in: space.id) }
        } else if let mirror = spaceMirror {
            Task {
                do { try await mirror.arrangePins(shown.map(\.id)) }
                catch { errorMessage = error.localizedDescription }
            }
        } else {
            changeSpaces { try thisMac.arrangePins(shown.map(\.id)) }
        }
    }

    /// Drops the spaces' pins of this Mac's conversations that were deleted, but not of one that only could not be read.
    private func unpinDeleted(_ gone: Set<UUID>) {
        let deleted = gone.filter { !FileManager.default.fileExists(atPath: repository.conversationDirectory(id: $0).path) }
        guard !deleted.isEmpty else { return }
        for space in spaceList.kept {
            for id in deleted {
                guard let held = spaces.heldPin(for: CustomSpace.Member(hub: nil, id: id), in: space, resolve: CustomSpace.Member.init) else { continue }
                changeSpaces { try spaceList.setPinned(false, held, in: space.id) }
            }
        }
    }

    /// How a conversation notifies: a group as set on its own, or else as set for all groups, on a joined Hub as the
    /// Hub keeps it for every device. Bots' own conversations notify every reply.
    func notifications(of conversationID: UUID) -> LinkNotifications {
        guard conversation(withID: conversationID)?.kind == .group else { return .all }
        if let mirror = hubMirror(forConversation: conversationID) {
            return LinkNotifications.effective(mirror.notifications(of: conversationID), inGroups: mirror.groupNotifications)
        }
        return LinkNotifications.effective(groupNotificationSettings.levels[conversationID].map(LinkNotifications.init(rawValue:)),
                                           inGroups: groupNotifications)
    }

    /// How a group was set to notify on its own; nil keeps the default.
    func chosenNotifications(of conversationID: UUID) -> LinkNotifications? {
        if let mirror = hubMirror(forConversation: conversationID) { return mirror.notifications(of: conversationID) }
        return groupNotificationSettings.levels[conversationID].map(LinkNotifications.init(rawValue:))
    }

    /// Whether a group notifies nothing and counts as nothing unread.
    func isMuted(_ conversationID: UUID) -> Bool { notifications(of: conversationID) == .muted }

    /// Groups only, and on a joined Hub only one that keeps mutes.
    func canMute(_ conversation: BotConversation) -> Bool {
        guard conversation.kind == .group else { return false }
        return hubMirror(forConversation: conversation.id).map(\.mutesGroups) ?? true
    }

    /// Whether a group may be set to Mentions only: on a joined Hub, only one that knows it.
    func canNotifyMentions(_ conversation: BotConversation) -> Bool {
        guard conversation.kind == .group else { return false }
        return hubMirror(forConversation: conversation.id).map(\.notifiesMentions) ?? true
    }

    /// How a group set to the default notifies, for the level menu.
    func defaultNotifications(of conversationID: UUID) -> LinkNotifications {
        hubMirror(forConversation: conversationID)?.groupNotifications ?? groupNotifications
    }

    func setMuted(_ muted: Bool, conversationID: UUID) {
        setNotifications(muted ? .muted : .default, conversationID: conversationID)
    }

    /// Sets how a group notifies, `default` keeping the level for all groups.
    func setNotifications(_ level: LinkNotifications, conversationID: UUID) {
        guard level != (chosenNotifications(of: conversationID) ?? .default),
              let conversation = conversations.first(where: { $0.id == conversationID }), canMute(conversation),
              level == .muted || level == .default || canNotifyMentions(conversation) else { return }
        // The mirror tells `onNotificationsChanged` at once, and again if the Hub refuses.
        if let mirror = hubMirror(forConversation: conversationID) {
            Task {
                do { try await mirror.setNotifications(level, conversation: conversationID) }
                catch { errorMessage = error.localizedDescription }
            }
            return
        }
        var updated = groupNotificationSettings
        updated.levels[conversationID] = level == .default ? nil : level.rawValue
        saveGroupNotifications(updated)
    }

    /// Every group with a Notifications level of its own, by name, for Settings.
    var groupsWithOwnNotifications: [GroupNotificationsChoice] {
        conversations.filter { $0.kind == .group }.compactMap { group in
            guard let level = chosenNotifications(of: group.id) else { return nil }
            let hub = hubMirror(forConversation: group.id).map { $0.pairing.hub?.name ?? "Noodle Hub" }
            return GroupNotificationsChoice(id: group.id, name: group.displayName, place: hub ?? "This Mac", level: level)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Puts every group back on the default: this Mac's own here, and each joined Hub's on that Hub, for all the
    /// person's devices.
    func resetGroupNotifications() {
        for group in groupsWithOwnNotifications where hubMirror(forConversation: group.id) != nil {
            setNotifications(.default, conversationID: group.id)
        }
        guard !groupNotificationSettings.levels.isEmpty else { return }
        var updated = groupNotificationSettings
        updated.levels = [:]
        saveGroupNotifications(updated)
    }

    /// How this Mac's own groups that keep the default notify: every reply, or only those naming the person.
    /// Choosing it here also chooses it on each joined Hub that knows Mentions only.
    var groupNotifications: LinkNotifications {
        get { groupNotificationSettings.inGroups == LinkNotifications.mentions.rawValue ? .mentions : .all }
        set {
            guard newValue == .all || newValue == .mentions else { return }
            for mirror in hubMirrors where mirror.notifiesMentions && mirror.groupNotifications != newValue {
                Task {
                    do { try await mirror.setGroupNotifications(newValue) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
            guard newValue != groupNotifications else { return }
            var updated = groupNotificationSettings
            updated.inGroups = newValue.rawValue
            saveGroupNotifications(updated)
        }
    }

    private func saveGroupNotifications(_ updated: GroupNotificationSettings) {
        do {
            try repository.saveGroupNotifications(updated)
            applyGroupNotifications(updated)
            thisMac.hub?.notificationsChanged()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Groups that became muted take back what they showed, and those that now notify only mentions take back
    /// what did not name the person.
    private func applyGroupNotifications(_ updated: GroupNotificationSettings) {
        let before = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, notifications(of: $0.id)) })
        groupNotificationSettings = updated
        for (id, level) in before where level != notifications(of: id) && notifications(of: id) != .all {
            withdrawNotifications(of: id)
        }
    }

    /// The owner changed how groups notify on another of their devices, through This Mac as a Hub.
    /// Levels of groups not loaded here yet stay, and a file that cannot be read now changes nothing, so that the next
    /// change saved here keeps them.
    private func reloadMutes() {
        guard let stored = try? repository.loadGroupNotifications() else { return }
        applyGroupNotifications(stored)
    }

    /// Takes back the replies a group showed in Notification Center.
    private func withdrawNotifications(of conversationID: UUID) {
        guard connectsServices else { return }
        AgentNotifications.withdraw(conversation: conversationID)
    }

    /// Whether a conversation shows in Unread: unread, and not a muted group, whose row only dims its dot.
    func countsAsUnread(_ conversation: BotConversation) -> Bool {
        hasUnreadMessages(in: conversation) && !isMuted(conversation.id)
    }

    /// The name that mentions the person in a conversation: as its Hub lists them, or this Mac account's full name.
    func mentionName(in conversationID: UUID) -> String {
        hubMirror(forConversation: conversationID)?.mentionName ?? ownerName()
    }

    /// Whether a new message notifies the person, as its conversation is set to.
    func notifies(_ message: ChatMessage) -> Bool {
        notifications(of: message.conversationID).notifies(message.body, name: mentionName(in: message.conversationID))
    }

    /// Runs on the main thread, so it reads only the conversations that changed since they were last read. With
    /// `keepingTranscripts` those shown already are left as they are, for a refresh in the background to read.
    func reload(keepingTranscripts: Bool = false) {
        storageReady = false
        do {
            try repository.prepare()
            (agents, setAsideAgents) = try repository.loadAgentsSettingAside()
            runtime.archivedAgentIDs = Set(agents.filter { $0.archivedAt != nil }.map(\.id))
            reloadBudgets()
            applySuspensions()
            activityWindows.synchronize(agents: agents)
            runtime.reloadAccess(agents: agents, repository: repository)
            try runtime.synchronizeWorkspaces(of: agents, repository: repository)
            if connectsServices {
                try messenger.start(agents: agents)
                // Provider skills appear after discovery; a bot's AGENTS.md lists them once they do.
                runtime.observeToolSkills(of: tools, repository: repository, shouldWake: { [weak self] id, names in
                    self?.shouldWakeForSkills(id, names: names) ?? false
                }) { [weak self] id in
                    self?.agents.first { $0.id == id }
                }
                try tools.start(agents: toolAgents)
                toolExtensions.start()
                startLocalResources()
                // Tools that watch their service wake the bots they are assigned to.
                connectionsController.watch(with: runtime)
            }
            let conversationsBefore = Set(conversations.map(\.id))
            let transcripts = try Self.loadTranscriptSnapshot(
                from: repository,
                currentConversations: conversations,
                currentMessages: messagesByConversation,
                currentAttachments: attachmentsByConversation,
                currentRevisions: transcriptRevisions,
                keepingCurrent: keepingTranscripts
            )
            // One being read in the background now began before this.
            transcriptGeneration &+= 1
            if transcripts.conversationsChanged { conversations = transcripts.conversations }
            tasksByAgent = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, (try? repository.currentTasks(agentID: $0.id)) ?? []) })
            approvals.reload(Dictionary(uniqueKeysWithValues: agents.map { ($0.id, (try? repository.currentApprovals(agentID: $0.id)) ?? []) }))
            backgrounds = Dictionary(uniqueKeysWithValues: conversations.map {
                ($0.id, (try? repository.loadBackground(conversationID: $0.id)) ?? ConversationBackground())
            })
            if transcripts.messagesChanged { messagesByConversation = transcripts.messages }
            if transcripts.attachmentsChanged { attachmentsByConversation = transcripts.attachments }
            transcriptRevisions = transcripts.revisions
            for conversation in conversations {
                drafts.restoreAnnotations(attachmentsByConversation[conversation.id, default: []],
                    messages: messagesByConversation[conversation.id, default: []], conversationID: conversation.id) { [repository] item in
                    // Metadata may outlive a missing draft file. Keep it out of the composer on reload.
                    (try? repository.attachmentFileURL(item).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
            }
            let knownConversationIDs = Set(conversations.map(\.id))
            // A paired Hub may still be reconnecting. Its drafts outlive this partial list.
            try? transcriptPositions.retainConversations(knownConversationIDs)
            try? patchReviewState.retainConversations(knownConversationIDs)
            conversationWindows.retainConversations(knownConversationIDs)
            let kept = try repository.keptConversationSettings()
            try thisMac.reloadPins()
            groupNotificationSettings = kept.notifications
            if kept.notificationsChanged { thisMac.hub?.notificationsChanged() }
            // Members out of reach stay stored, so a space is never pruned here.
            spaceList.reload()
            unpinDeleted(conversationsBefore.subtracting(knownConversationIDs))
            unread = try ConversationUnread.load(from: repository, keeping: knownConversationIDs)
            runtime.refresh(agents: agents)
            refreshAppShortcuts()
            storageReady = true
            dropCallsOfGoneBots()
            announceSetAsideAgents()

            if let selectedConversationID,
               conversations.contains(where: { $0.id == selectedConversationID }) {
                return
            }
            guard libraryShown == nil else { return }
            selectedConversationID = savedConversationID ?? conversations.first { !isArchived($0) }?.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Says once why each newly set-aside bot can't start, with the steps that fix it when there are some.
    /// One that loads again is forgotten, so it is told again if it is set aside again.
    private func announceSetAsideAgents() {
        let new = setAsideAgents.filter { !announcedSetAsideAgents.contains($0) }
        announcedSetAsideAgents = setAsideAgents
        guard !new.isEmpty else { return }
        let message = new.map { "\($0.displayName ?? "A bot") can't start. \($0.message)" }.joined(separator: "\n\n")
        errorLink = new.lazy.compactMap(\.helpURL).first.map { ErrorLink(message: message, title: "Upgrade Steps", url: $0) }
        errorMessage = message
    }

    /// Bots that are not archived, the ones a message or a new group can reach.
    var activeAgents: [AgentRecord] { agents.filter { $0.archivedAt == nil } }

    var archivedGroups: [BotConversation] {
        conversations.filter { $0.kind == .group && $0.archivedAt != nil }
    }

    /// A group is archived itself; a bot's direct conversation follows its bot.
    /// Views may hold an older copy, so the current one decides.
    func isArchived(_ conversation: BotConversation) -> Bool {
        current(conversation).isArchived(bot: agent(withID:))
    }

    func activeParticipants(for conversation: BotConversation) -> [AgentRecord] {
        participants(for: conversation).filter { $0.archivedAt == nil }
    }

    func shownParticipants(for conversation: BotConversation) -> [AgentRecord] {
        conversation.shownParticipants(bot: agent(withID:))
    }

    /// Why nothing can be sent here, shown in place of the composer's prompt.
    func composerUnavailableReason(for conversation: BotConversation) -> String? {
        let conversation = current(conversation)
        return ComposerAvailability.unavailableReason(for: conversation, members: participants(for: conversation), member: "bot")
    }

    /// A joined Hub's archived bots, by their conversations, and its archived groups.
    func archivedConversations(on mirror: HubMirror) -> [BotConversation] {
        conversations.filter { mirror.owns(conversation: $0.id) && isArchived($0) }
    }

    func unarchive(_ conversation: BotConversation) {
        if conversation.kind == .group {
            setArchived(false, conversationID: conversation.id)
        } else if let agent = participants(for: conversation).first {
            setArchived(false, agentID: agent.id)
        }
    }

    private func current(_ conversation: BotConversation) -> BotConversation {
        self.conversation(withID: conversation.id) ?? conversation
    }

    func canScheduleArchive(of group: BotConversation) -> Bool {
        guard let current = conversation(withID: group.id), current.kind == .group, current.isShownHere,
              current.keptOn == nil, current.archivedAt == nil else { return false }
        return hubMirror(forConversation: current.id)?.schedulesGroupArchive != false
    }

    func archiveReminder(_ message: ChatMessage) -> BotConversation? {
        guard message.author == .system, let group = conversation(withID: message.conversationID),
              group.archiveAt != nil, group.archiveWarningID == message.id, canScheduleArchive(of: group) else { return nil }
        return group
    }

    func keepLonger(_ message: ChatMessage, schedule: LinkGroupArchiveSchedule) {
        guard let group = archiveReminder(message) else { return }
        if let mirror = hubMirror(forConversation: group.id) {
            Task {
                do { try await mirror.keepLonger(group.id, warning: message.id, schedule: schedule) }
                catch { errorMessage = error.localizedDescription }
            }
            return
        }
        do {
            let updated = try repository.setGroupArchiveSchedule(schedule, conversationID: group.id)
            try groupEdited(from: group, to: updated)
        } catch { errorMessage = error.localizedDescription }
    }

    /// Archiving keeps the bot's workspace, memory and conversations; it only stops it running.
    @discardableResult
    func setArchived(_ archived: Bool, agentID: UUID) -> Bool {
        // A Hub's bot is archived there, for all its owner's devices; the copy here follows.
        if let mirror = hubMirror(forAgent: agentID) {
            Task {
                do { try await mirror.setArchived(archived, localAgentID: agentID) }
                catch { errorMessage = error.localizedDescription }
            }
            return true
        }
        do {
            let updated = try repository.setAgentArchived(archived, agentID: agentID)
            if let index = agents.firstIndex(where: { $0.id == agentID }) { agents[index] = updated }
            runtime.archivedAgentIDs = Set(agents.filter { $0.archivedAt != nil }.map(\.id))
            dropCallsOfGoneBots()
            if archived { approvals.endGrants(of: agentID) }
            // Out of the sidebar, an unread chat could never be read.
            if archived, let direct = conversations.first(where: { $0.kind == .direct && $0.participantIDs == [agentID] }) {
                markConversationRead(direct.id)
                if selectedConversationID == direct.id { selectedConversationID = nil }
            }
            refreshAppShortcuts()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setArchived(_ archived: Bool, conversationID: UUID) -> Bool {
        if let mirror = hubMirror(forConversation: conversationID) {
            Task {
                do { try await mirror.setArchived(archived, conversation: conversationID) }
                catch { errorMessage = error.localizedDescription }
            }
            return true
        }
        do {
            let before = conversations.first { $0.id == conversationID }
            let updated = try repository.setConversationArchived(archived, conversationID: conversationID)
            if let index = conversations.firstIndex(where: { $0.id == conversationID }) { conversations[index] = updated }
            restartBots(BotConversation.botsWithChangedFolders(from: before, to: updated))
            groupArchiveChanged(to: updated)
            relayKeptGroups()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func groupArchiveChanged(to group: BotConversation) {
        if group.archivedAt != nil {
            markConversationRead(group.id)
            if selectedConversationID == group.id { selectedConversationID = nil }
        }
        refreshAppShortcuts()
    }

    @ObservationIgnored private var nextGroupArchiveCheck = Date.distantPast

    /// The Hub decides for its groups. A group this Mac keeps can have Hub bots
    /// in it too, so use the same local and remote working states as the sidebar.
    func checkGroupArchives(now: Date = Date()) {
        guard storageReady, now >= nextGroupArchiveCheck else { return }
        do {
            let result = try repository.checkGroupArchives(now: now, keeps: {
                $0.isShownHere && self.hubMirror(forConversation: $0.id) == nil
            }, isWorking: { self.runtimeStatus(for: $0) == .working })
            if !result.changedGroupIDs.isEmpty {
                let before = conversationsByID
                refreshTranscripts()
                for id in result.changedGroupIDs {
                    guard let group = conversationsByID[id] else { continue }
                    if group.archivedAt != nil {
                        if agentsStarted { restartBots(BotConversation.botsWithChangedFolders(from: before[id], to: group)) }
                        groupArchiveChanged(to: group)
                    }
                    // When opening only for export the bots are still held. They
                    // read the persisted notices when allowed to start.
                    if agentsStarted, group.archivedAt == nil { runtime.notify(participants(for: group), repository: repository) }
                }
                relayKeptGroups()
                thisMac.hub?.bots.checkForChanges()
            }
            nextGroupArchiveCheck = result.nextCheck ?? .distantFuture
        } catch {
            errorMessage = error.localizedDescription
            nextGroupArchiveCheck = now.addingTimeInterval(60)
        }
    }

    /// Keeps one mirror per joined Hub, keeps their bots out of this Mac's runtime, and
    /// follows each Hub while Noodle monitors its bots.
    func refreshHubMirrors() {
        let pairings = hubs.hubs
        let kept = pairings.map { pairing in
            hubMirrors.first { $0.pairing === pairing } ?? {
                let mirror = HubMirror(pairing: pairing, repository: repository, directory: pairing.directory)
                mirror.library.onShareRevoked = { [weak self, weak mirror] id in
                    guard let mirror else { return }
                    self?.surfacePanels.revokeShare(id, on: mirror)
                }
                mirror.onChange = { [weak self] in self?.hubBotsChanged() }
                mirror.onBotChanged = { [weak self] in self?.hubBotChanged($0) }
                mirror.onRead = { [weak self] in self?.readElsewhere($0, upTo: $1) }
                mirror.onBackgroundChanged = { [weak self] in self?.reloadBackground(of: $0) }
                mirror.onNotificationsChanged = { [weak self] id in
                    if self?.notifications(of: id) != .all { self?.withdrawNotifications(of: id) }
                    self?.updateDockBadge()
                }
                mirror.onCallRinging = { [weak self] in self?.ringHubCall($0) }
                mirror.onCallStopped = { [weak self] in self?.stopRinging($0) }
                // People on the Hub talk to this Mac's own bots there, which run here.
                mirror.hosting.onMessages = { [weak self] ids in
                    guard let self else { return }
                    self.runtime.notify(self.agents.filter { ids.contains($0.id) }, repository: self.repository)
                }
                mirror.hosting.phase = { [weak self] in self?.runtime.snapshot(for: $0).phase }
                mirror.hosting.questions = { [weak self] in
                    (self?.applets.permissionQuestions ?? []).map { LinkHostedQuestion(botID: $0.agentID, question: LinkNoodletPermission($0)) }
                }
                mirror.hosting.answerQuestion = { [weak self] in
                    guard let self else { throw LinkError("Noodle is quitting.") }
                    try await self.applets.answerPermission(bot: $0.botID, question: $0.question.id, allow: $0.allow)
                }
                // In a Hub's group, this Mac's own bots hear what the person wrote elsewhere as if written here.
                mirror.onGroupArrivals = { [weak self] conversationID, members, messages in
                    guard let self, let group = try? self.repository.loadConversations().first(where: { $0.id == conversationID }) else { return }
                    let bots = self.agents.filter { members.contains($0.id) && self.runsHere($0.id) }
                    if let written = messages.last(where: { $0.author == .user }) {
                        self.runtime.notify(bots, in: group, body: written.body, repository: self.repository)
                    } else {
                        self.runtime.notify(bots, repository: self.repository)
                    }
                }
                mirror.onNote = { [weak self] bot, note in
                    guard let self else { return }
                    self.runtime.wake(bot, note: note, repository: self.repository)
                }
                mirror.onSignInPage = { [weak self] connection, url in
                    guard let self else { throw ToolProviderError("Noodle is closing.") }
                    return try await self.connectionsController.authorizeInBrowser(url, callbackURL: ToolConnectionsController.redirectURI(for: connection.draft.endpoint))
                }
                return mirror
            }()
        }
        for (id, task) in hubMirrorTasks where !kept.contains(where: { ObjectIdentifier($0) == id }) {
            task.cancel()
            hubMirrorTasks[id] = nil
        }
        hubMirrors = kept
        runtime.remoteAgentIDs = kept.reduce(into: Set<UUID>()) { $0.formUnion($1.remoteAgentIDs) }
        noteAgentLocations()
        guard transcriptRefreshTask != nil else { return }
        for mirror in kept where hubMirrorTasks[ObjectIdentifier(mirror)] == nil {
            hubMirrorTasks[ObjectIdentifier(mirror)] = Task { await mirror.run() }
        }
    }

    /// The Hub a harness choice in the bot editor runs on; nil for a harness on this Mac.
    func hubMirror(forHarness identifier: String) -> HubMirror? {
        guard let choice = HubHarnessChoice(identifier: identifier) else { return nil }
        return hubMirrors.first { $0.pairing.hub?.key == choice.hub }
    }

    /// The harnesses the bot editor offers: this Mac's, then what each joined Hub lends. A new bot can start
    /// anywhere; one already made keeps to where it is, since its workspace and history stay there.
    func harnessChoices(for agent: AgentRecord?) -> (installations: [HarnessInstallation], hubs: [HubHarnessSection]) {
        let mirror = agent.flatMap { hubMirror(forAgent: $0.id) }
        let lent = hubs.hubs.compactMap { pairing -> HubHarnessSection? in
            guard let hub = pairing.hub, agent == nil || mirror?.pairing.hub?.key == hub.key,
                  let harnesses = pairing.status?.harnesses, !harnesses.isEmpty else { return nil }
            return HubHarnessSection(name: hub.name, choices: harnesses.map {
                (HubHarnessChoice(hub: hub.key, provider: $0.provider, profile: $0.profile), $0)
            })
        }
        return (mirror == nil ? runtime.availableInstallations : [], lent)
    }

    /// Whether a bot already made can run on a harness: only one of where it is, this Mac or its Hub.
    private func harness(_ identifier: String, isWhere agent: AgentRecord) -> Bool {
        let hub = HubHarnessChoice(identifier: identifier)?.hub
        guard let mirror = hubMirror(forAgent: agent.id) else { return runsHere(agent.id) && hub == nil }
        return hub != nil && hub == mirror.pairing.hub?.key
    }

    func hubMirror(forConversation id: UUID) -> HubMirror? {
        hubMirrors.first { $0.owns(conversation: id) }
    }

    func hubMirror(forAgent id: UUID) -> HubMirror? {
        hubMirrors.first { $0.localAgentIDs.contains(id) }
    }

    /// Whether someone shared this bot with this Mac's user on a Noodle Hub, who then only talks with it.
    func isShared(_ agentID: UUID) -> Bool { hubMirror(forAgent: agentID)?.owner(ofAgent: agentID) != nil }

    /// Takes the chat effect waiting in a conversation now in front: this Mac's own, or one waiting on the Hub the
    /// conversation is on, for whichever device shows it first.
    func takeEffect(in conversationID: UUID) async -> (id: UUID, kind: String)? {
        if let mirror = hubMirror(forConversation: conversationID) {
            guard mirror.hasWaitingEffect(in: conversationID) else { return nil }
            return await mirror.takeEffect(in: conversationID).map { ($0.id, $0.kind) }
        }
        let repository = repository
        // Filesystem I/O and locking must not block the main thread.
        return await Task.detached(priority: .utility) {
            try? repository.takePendingEffect(conversationID: conversationID)
        }.value.map { ($0.id, $0.kind) }
    }

    /// The people a conversation's bots are shared with on Noodle Hubs, whom the @ menu offers by name.
    func sharedPeople(in conversation: BotConversation) -> [String] {
        conversation.participantIDs.flatMap { id in
            (hubMirror(forAgent: id).map { $0.owner(ofAgent: id) == nil ? $0.sharedNames(agent: id) : [] } ?? [])
                + hubMirrors.flatMap { $0.hosting.sharedNames(agent: id) }
        }
    }

    /// A bot here's sharing on each Hub it can be shared through, for its owner's phone.
    func hubSharing(ofAgent id: AgentRecord.ID) async -> [LinkHubSharing] {
        await sharingHubs(forLocalAgent: id).sharing(of: id)
    }

    /// Shares a bot here with exactly `people` on one of the Hubs it can be shared through, by its ID for this Mac's devices.
    func share(agentID id: AgentRecord.ID, onHub hubID: String, with people: [UUID]) async throws {
        guard let agent = agents.first(where: { $0.id == id }) else { throw LinkError("There is no such bot.") }
        try await sharingHubs(forLocalAgent: id).share(agent, onHub: hubID, with: people)
    }

    /// The joined Hubs a bot on this Mac can be shared through: each it is shared on, and each whose people may share bots.
    func sharingHubs(forLocalAgent id: AgentRecord.ID) -> [HubMirror] {
        guard runsHere(id) else { return [] }
        return hubMirrors.filter { $0.hosting.hostedAgentIDs.contains(id) || $0.pairing.status?.canShareBots == true }
    }

    /// Whether the bot runs on this Mac, so its activity and workspace are here to show.
    func runsHere(_ agentID: UUID) -> Bool { runtime.runsHere(agentID) }

    private var localAgents: [AgentRecord] { agents.filter { runsHere($0.id) } }

    /// The bots Settings > Bots lists: those someone shared on a Hub have nothing to set.
    /// Neither one shared with this Mac's user nor one another of their devices runs.
    var configurableAgents: [AgentRecord] { agents.filter { id in !isShared(id.id) && !hubMirrors.contains { $0.runsElsewhere(id.id) } } }

    func joinHub(_ invitation: String) async {
        await hubs.join(invitation)
        refreshHubMirrors()
    }

    /// Forgets the Hub here. Bots kept on it stay there for this user's other devices.
    func leaveHub(_ pairing: HubPairing) {
        let mirror = hubMirrors.first { $0.pairing === pairing }
        if let hub = pairing.hub?.key.x963, let person = pairing.status?.userID {
            NoodletInternetConsent().revoke(hub: hub, person: person)
        }
        if let mirror { drafts.forget(Set(mirror.localConversationIDs)) }
        mirror?.library.forgetShares()
        mirror?.forgetLocalCopies()
        hubs.leave(pairing)
        refreshHubMirrors()
        reload()
    }

    /// A bot added or moved one of its tasks through Messenger.
    func reloadTasks(of id: UUID) {
        tasksByAgent[id] = (try? repository.currentTasks(agentID: id)) ?? []
    }

    /// Open tasks of bots that show their tasks, in the shown space: those waiting on the person first,
    /// then the ones in progress, then those waiting on someone else, the most recently changed first
    /// within each. A task is in the space when its conversation is.
    func openTasks(waitingOnMeOnly: Bool) -> [(agent: AgentRecord, task: AgentTask)] {
        AgentTask.openList(agents.map { agent in
            (agent, (tasksByAgent[agent.id] ?? []).filter { task in conversationID(for: task, of: agent.id).map(spaceHolds) ?? false })
        }, waitingOnMeOnly: waitingOnMeOnly)
    }

    /// Where a task's conversation is: its own, or else the person's direct one with its bot.
    func conversationID(for task: AgentTask, of agentID: UUID) -> UUID? {
        task.conversationID(in: conversations, agentID: agentID)
    }

    func taskAgentName(_ id: UUID) -> String? { agents.first { $0.id == id }?.displayName }
    /// Opens a task's conversation at the message the task is about, which is only in the task's own conversation.
    func openConversation(for task: AgentTask, of agentID: UUID) {
        guard let id = conversationID(for: task, of: agentID) else { return }
        if let messageID = task.messageID, id == task.conversationID { revealMessage(messageID, in: id, highlights: true) }
        selectedConversationID = id
    }
    func reportTaskError(_ message: String) { errorMessage = message }

    /// Sends the person's words about a task to its conversation, carrying the task so its bot knows
    /// which one to move on. Only the bot changes the task.
    func sendFeedback(_ text: String, on task: AgentTask, of agentID: UUID) throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let conversationID = conversationID(for: task, of: agentID),
              let conversation = conversations.first(where: { $0.id == conversationID }) else { return }
        let message = try repository.sendUserMessage(conversationID: conversationID, body: body,
                                                     task: TaskReference(task, agentID: agentID))
        messagesByConversation[conversationID, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[index].updatedAt = message.createdAt
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        runtime.notify(participants(for: conversation), repository: repository)
        sendToHub(conversationID)
    }

    /// A bot set its status through Messenger.
    private func reloadStatus(of id: UUID) {
        guard let index = agents.firstIndex(where: { $0.id == id }),
              let saved = try? repository.loadAgents().first(where: { $0.id == id }) else { return }
        agents[index].status = saved.status
        agents[index].statusSetAt = saved.statusSetAt
    }

    /// Asks for the Export window, as the `export` link does, until a main window takes the request.
    private(set) var exportRequests = 0
    private var exportRequestsTaken = 0

    /// Whether `url` is the link that opens Export; opening it shows the window.
    @discardableResult
    func openExportLink(_ url: URL) -> Bool {
        guard url.host == Self.exportHost else { return false }
        exportRequests += 1
        return true
    }

    /// Whether Export was asked for and not yet opened. Taken once: a main window opened after the export
    /// window was closed brought it back, as it saw the old request again.
    func takeExportRequest() -> Bool {
        guard exportRequestsTaken < exportRequests else { return false }
        exportRequestsTaken = exportRequests
        return true
    }
    static let exportHost = "export"

    /// The bots that run on this Mac and can move to another machine.
    var exportableAgents: [AgentRecord] {
        agents.filter { runsHere($0.id) && $0.archivedAt == nil && !isShared($0.id) }
    }

    /// The groups that can move with them: every bot in each can.
    var exportableGroups: [BotConversation] {
        NoodleExport.groups(in: conversations, movable: Set(exportableAgents.map(\.id)))
    }

    /// Holds this Mac's bots while Noodle opened to export some: none starts until the Export window closes.
    func holdForExport() {
        runtime.hold(Dictionary(exportableAgents.map { ($0.id, "Held while bots are exported") }) { first, _ in first }, for: .export)
    }

    /// Lets the bots held for an export go, starting each that runs here.
    func releaseExportHold() {
        let released = runtime.hold([:], for: .export)
        guard agentsStarted else { return }
        for agent in agents where released.contains(agent.id) && runsHere(agent.id) && agent.archivedAt == nil {
            runtime.start(agent: agent, repository: repository)
        }
    }

    /// Packs these bots and groups into one export in `folder` to move to another machine, and archives them here,
    /// each bot marked as moved: a bot then shows up from a Hub under its own ID and takes its place in its groups here.
    func moveOut(bots: [UUID], groups: [UUID], into folder: URL) throws -> URL {
        defer { reload() }
        return try runtime.moveOut(bots: bots, groups: groups, into: folder, repository: repository)
    }

    /// Takes bots and groups exported on another machine here, each under its own ID.
    func importExport(from bundle: URL) {
        do {
            let contents = try runtime.importExport(from: bundle, repository: repository)
            reload()
            if agentsStarted { for agent in contents.bots { runtime.start(agent: agent, repository: repository) } }
            if connectsServices { giveFaces() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Keeps where this Mac's bots and its Hubs' bots run, and which of the Hubs' bots cannot answer for now, which
    /// Messenger tells the bots in a group.
    private func noteAgentLocations() {
        let locations = HubMirror.agentLocations(here: Host.current().localizedName ?? "Mac", mirrors: hubMirrors)
        if locations != notedLocations {
            notedLocations = locations
            try? repository.saveAgentLocations(locations)
        }
        let unavailable = HubMirror.unavailableAgents(mirrors: hubMirrors)
        if unavailable != notedUnavailable {
            notedUnavailable = unavailable
            try? repository.saveUnavailableAgents(unavailable)
        }
    }
    @ObservationIgnored private var notedLocations: AgentLocations?
    @ObservationIgnored private var notedUnavailable: [UUID: String]?

    /// A bot on a Hub changed its status, its tasks or the calls it holds, as `messenger` tells of a bot here.
    func hubBotChanged(_ id: UUID) {
        reloadStatus(of: id)
        reloadTasks(of: id)
        approvals.reload(agent: id)
    }

    /// Returns the reading of what was said meanwhile, which the main thread does not wait for.
    @discardableResult func hubBotsChanged() -> Task<Void, Never> {
        runtime.remoteAgentIDs = hubMirrors.reduce(into: Set<UUID>()) { $0.formUnion($1.remoteAgentIDs) }
        noteAgentLocations()
        if let selectedConversationID, !((try? repository.loadConversations()) ?? []).contains(where: { $0.id == selectedConversationID }) {
            self.selectedConversationID = nil
        }
        reload(keepingTranscripts: true)
        return Task { await refreshTranscriptsInBackground() }
    }

    private func openCreatedConversation(_ conversation: BotConversation, background: BackgroundSelection?) {
        selectedConversationID = conversation.id
        joinShownSpace(conversation.id)
        applyChosenBackground(background, to: conversation)
        createdConversationToFocus = conversation.id
        refreshAppShortcuts()
    }

    /// `connectionIDs`, `computerIDs` and `browserIDs` are the person's on that Hub, not this Mac's.
    private func createHubAgent(on choice: HubHarnessChoice, draft: LinkBotDraft, connectionIDs: Set<UUID>,
                                computerIDs: Set<UUID>, browserIDs: Set<UUID>, background: BackgroundSelection?,
                                introduces: Bool) -> Bool {
        guard let mirror = hubMirrors.first(where: { $0.pairing.hub?.key == choice.hub }) else {
            errorMessage = "Join that Noodle Hub again before creating a bot on it."
            return false
        }
        creationSheet = nil
        Task {
            do {
                let agent = try await mirror.createBot(draft)
                guard let conversation = conversations.first(where: {
                    $0.kind == .direct && $0.guest == nil && $0.participantIDs == [agent.id]
                }) else { throw LinkError("The bot was created, but its chat is unavailable.") }
                openCreatedConversation(conversation, background: background)
                do {
                    if !connectionIDs.isEmpty { try await mirror.assignConnections(connectionIDs, toAgent: agent.id) }
                    if !computerIDs.isEmpty { try await mirror.assignComputers(computerIDs, toAgent: agent.id) }
                    if !browserIDs.isEmpty { try await mirror.assignBrowsers(browserIDs, toAgent: agent.id) }
                } catch {
                    assignmentProblems[conversation.id] = error.localizedDescription
                }
                if introduces { try? await mirror.introduce(agent.id) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        return true
    }

    /// Sends what was just written in a conversation with a bot on a Hub.
    private func sendToHub(_ conversationID: UUID) {
        guard let mirror = hubMirrors.first(where: { $0.relays(conversation: conversationID) }) else { return }
        Task { await mirror.pushPending() }
    }

    /// Takes a Noodle Hub invitation link to Settings > Companions. Returns false for any other link.
    func receiveHubInvitation(_ url: URL) -> Bool {
        guard url.host == LinkInvitation.urlHost else { return false }
        pendingHubInvitation = url.absoluteString
        selectedSettingsTab = .hub
        return true
    }

    func createAgent(
        named name: String,
        harnessIdentifier: String,
        modelIdentifier: String?,
        reasoningEffort: String?,
        avatarSymbolName: String?,
        avatarColorIndex: Int,
        avatarImageData: Data?,
        publicDescription: String,
        backstory: String,
        mcpConnectionIDs: Set<UUID> = [],
        computerIDs: Set<UUID> = [],
        browserIDs: Set<UUID> = [],
        calendarIDs: Set<String> = [],
        reminderListIDs: Set<String> = [],
        imageGeneration: Bool = false,
        folders: [AgentFolder] = [],
        harnessProfile: UUID? = nil,
        voice: String? = nil,
        background: BackgroundSelection? = nil,
        introduces: Bool = true
    ) -> Bool {
        if let choice = HubHarnessChoice(identifier: harnessIdentifier) {
            var draft = LinkBotDraft(
                name: name, provider: choice.provider, profile: choice.profile,
                model: modelIdentifier.flatMap { $0.isEmpty ? nil : $0 },
                reasoningEffort: reasoningEffort.flatMap { $0.isEmpty ? nil : $0 }, publicDescription: publicDescription,
                backstory: backstory, avatarSymbolName: avatarSymbolName, avatarColorIndex: avatarColorIndex,
                avatarImageData: avatarImageData)
            draft.voice = validVoice(voice, harnessIdentifier: choice.provider)
            draft.imageGeneration = imageGeneration
            return createHubAgent(on: choice, draft: draft, connectionIDs: mcpConnectionIDs, computerIDs: computerIDs, browserIDs: browserIDs,
                                  background: background, introduces: introduces)
        }
        guard runtime.availableInstallations.contains(where: { $0.provider.rawValue == harnessIdentifier }) else {
            errorMessage = "Set up a supported harness in Settings before creating a bot."
            return false
        }
        var created: CreatedAgentWorkspace?
        do {
            try connectionsController.validateAssignment(mcpConnectionIDs)
            try computers.validate(computerIDs)
            try browsers.validate(browserIDs)
            try calendars.validate(calendarIDs)
            try reminders.validate(reminderListIDs)
            try AgentSettingsCheckpoint(repository: repository).undoing({
                let result = try repository.createAgent(
                    named: name, harnessIdentifier: harnessIdentifier,
                    modelIdentifier: modelIdentifier, reasoningEffort: reasoningEffort,
                    publicDescription: publicDescription, avatarSymbolName: avatarSymbolName,
                    avatarColorIndex: avatarColorIndex, avatarImageData: avatarImageData, backstory: backstory,
                    iconChosen: true
                )
                created = result
                if !folders.isEmpty { try repository.updateAgentFolders(result.agent, folders: folders) }
                if let profile = validHarnessProfile(harnessProfile, harnessIdentifier: harnessIdentifier) {
                    try repository.updateAgentHarnessProfile(result.agent, profile: profile)
                }
                if let voice = validVoice(voice, harnessIdentifier: harnessIdentifier) {
                    try repository.updateAgentVoice(result.agent, voice: voice)
                }
                try connectionsController.assign(mcpConnectionIDs, to: result.agent, synchronizeWorkspace: false)
                try computers.assign(computerIDs, to: result.agent, synchronizeWorkspace: false)
                try browsers.assign(browserIDs, to: result.agent, synchronizeWorkspace: false)
                try calendars.assign(calendarIDs, to: result.agent, synchronizeWorkspace: false)
                try reminders.assign(reminderListIDs, to: result.agent, synchronizeWorkspace: false)
                try self.imageGeneration.assign(imageGeneration, to: result.agent)
                try repository.synchronizeAgentWorkspace(result.agent)
            }, undo: {
                try reloadAssignments()
                if let created {
                    try repository.deleteConversation(id: created.conversation.id)
                    try FileManager.default.removeItem(at: repository.storage(for: created.agent.id).package)
                }
            })
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        guard let created else { return false }
        if !folders.isEmpty {
            AccessLog.foldersChanged(bot: created.agent.id, name: created.agent.displayName, from: [],
                                     to: (try? repository.loadAgentFolders(created.agent)) ?? folders)
        }
        // Publish app state and access only after all settings have been saved.
        agents.append(created.agent)
        runtime.authorizeSelectedHarness(created.agent, repository: repository)
        conversations.insert(created.conversation, at: 0)
        messagesByConversation[created.conversation.id] = []
        attachmentsByConversation[created.conversation.id] = []
        startAgentServicesAfterSave()
        runtime.refresh(agents: agents)
        runtime.start(agent: created.agent, repository: repository)
        if introduces { runtime.introduce([created.agent.id], in: created.conversation.id, repository: repository) }
        openCreatedConversation(created.conversation, background: background)
        creationSheet = nil
        return true
    }

    func updateAgent(
        _ agent: AgentRecord,
        name: String,
        harnessIdentifier: String,
        modelIdentifier: String?,
        reasoningEffort: String?,
        avatarSymbolName: String?,
        avatarColorIndex: Int,
        avatarImageData: Data?,
        publicDescription: String,
        backstory: String,
        mcpConnectionIDs: Set<UUID>? = nil,
        computerIDs: Set<UUID>? = nil,
        browserIDs: Set<UUID>? = nil,
        calendarIDs: Set<String>? = nil,
        reminderListIDs: Set<String>? = nil,
        imageGeneration: Bool? = nil,
        folders: [AgentFolder]? = nil,
        harnessProfile: UUID?? = nil,
        sharedWith: Set<UUID>? = nil,
        sharedOnHubs: [URL: Set<UUID>]? = nil,
        voice: String?? = nil
    ) -> Bool {
        guard harness(harnessIdentifier, isWhere: agent) else {
            errorMessage = "Choose a harness from where this bot runs."
            return false
        }
        if let mirror = hubMirror(forAgent: agent.id) {
            let choice = HubHarnessChoice(identifier: harnessIdentifier)
            var draft = LinkBotDraft(name: name, provider: choice?.provider ?? harnessIdentifier, profile: choice?.profile,
                                     model: modelIdentifier.flatMap { $0.isEmpty ? nil : $0 },
                                     reasoningEffort: reasoningEffort.flatMap { $0.isEmpty ? nil : $0 },
                                     publicDescription: publicDescription, backstory: backstory, avatarSymbolName: avatarSymbolName,
                                     avatarColorIndex: avatarColorIndex, avatarImageData: avatarImageData)
            // Nil keeps the voice the Hub has.
            draft.voice = voice.flatMap { validVoice($0, harnessIdentifier: draft.provider) } ?? self.voice(for: agent)
            draft.imageGeneration = imageGeneration ?? mirror.imageGeneration(forAgent: agent.id)
            agentBeingEdited = nil
            Task {
                do {
                    try await mirror.updateBot(localAgentID: agent.id, with: draft)
                    // The Hub's connections, computers and browsers, chosen in their tabs.
                    if let mcpConnectionIDs, mcpConnectionIDs != mirror.connectionIDs(forAgent: agent.id) {
                        try await mirror.assignConnections(mcpConnectionIDs, toAgent: agent.id)
                    }
                    if let computerIDs, computerIDs != mirror.computerIDs(forAgent: agent.id) {
                        try await mirror.assignComputers(computerIDs, toAgent: agent.id)
                    }
                    if let browserIDs, browserIDs != mirror.browserIDs(forAgent: agent.id) {
                        try await mirror.assignBrowsers(browserIDs, toAgent: agent.id)
                    }
                    if let sharedWith, sharedWith != Set(mirror.sharedWith(agent: agent.id)) {
                        try await mirror.share(localAgentID: agent.id, with: Array(sharedWith))
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return true
        }
        var checkpoint: AgentSettingsCheckpoint?
        let updated: AgentRecord
        let previousBackstory: String
        var updatedConversations = conversations
        // What the bot had, to tell it what it was given or lost once the whole edit is saved.
        let computersBefore = computers.selectedIDs(for: agent), browsersBefore = browsers.selectedIDs(for: agent)
        let computersListed = computers.registry.computers, browsersListed = browsers.registry.browsers
        let foldersBefore: [AgentFolder] = folders == nil ? [] : (try? repository.loadAgentFolders(agent)) ?? []
        do {
            if let mcpConnectionIDs { try connectionsController.validateAssignment(mcpConnectionIDs) }
            if let computerIDs { try computers.validate(computerIDs, for: agent) }
            if let browserIDs { try browsers.validate(browserIDs, for: agent) }
            if let calendarIDs { try calendars.validate(calendarIDs) }
            if let reminderListIDs { try reminders.validate(reminderListIDs) }
            previousBackstory = try repository.loadAgentBackstory(agent)
            checkpoint = try AgentSettingsCheckpoint(repository: repository, agent: agent, conversations: conversations)
            // Nil keeps the saved profile, unless the harness no longer matches it.
            let savedProfile = try repository.loadAgentHarnessProfile(agent)
            let profile = validHarnessProfile(harnessProfile ?? savedProfile, harnessIdentifier: harnessIdentifier)
            updated = try repository.updateAgent(
                agent, displayName: name, harnessIdentifier: harnessIdentifier,
                modelIdentifier: modelIdentifier, reasoningEffort: reasoningEffort,
                publicDescription: publicDescription, avatarSymbolName: avatarSymbolName,
                avatarColorIndex: avatarColorIndex, avatarImageData: avatarImageData, harnessProfile: .some(profile)
            )
            for index in updatedConversations.indices where updatedConversations[index].kind == .direct &&
                updatedConversations[index].participantIDs == [agent.id] {
                updatedConversations[index].displayName = updated.displayName
                updatedConversations[index].updatedAt = updated.updatedAt
                try repository.updateConversation(updatedConversations[index])
            }
            try repository.updateAgentBackstory(updated, backstory: backstory)
            if let folders { try repository.updateAgentFolders(updated, folders: folders) }
            if let voice { try repository.updateAgentVoice(updated, voice: validVoice(voice, harnessIdentifier: harnessIdentifier)) }
            if let mcpConnectionIDs { try connectionsController.assign(mcpConnectionIDs, to: updated, synchronizeWorkspace: false) }
            if let computerIDs { try computers.assign(computerIDs, to: updated, synchronizeWorkspace: false) }
            if let browserIDs { try browsers.assign(browserIDs, to: updated, synchronizeWorkspace: false) }
            if let calendarIDs { try calendars.assign(calendarIDs, to: updated, synchronizeWorkspace: false) }
            if let reminderListIDs { try reminders.assign(reminderListIDs, to: updated, synchronizeWorkspace: false) }
            if let imageGeneration { try self.imageGeneration.assign(imageGeneration, to: updated) }
            try repository.synchronizeAgentWorkspace(updated)
        } catch {
            var detail = error.localizedDescription
            if let checkpoint {
                do {
                    try checkpoint.restore()
                    try reloadAssignments()
                    // Generated skills derive from the restored settings. A damaged
                    // workspace may still need repair before it can be synchronized.
                    try repository.synchronizeAgentWorkspace(agent)
                } catch { detail += " Previous settings were restored where possible; workspace repair is still needed: \(error.localizedDescription)" }
            }
            errorMessage = detail
            return false
        }
        if let index = agents.firstIndex(where: { $0.id == agent.id }) { agents[index] = updated }
        conversations = updatedConversations
        if let folders {
            AccessLog.foldersChanged(bot: updated.id, name: updated.displayName, from: foldersBefore,
                                     to: (try? repository.loadAgentFolders(updated)) ?? folders)
        }
        runtime.authorizeSelectedHarness(updated, repository: repository)
        startAgentServicesAfterSave()
        runtime.restart(agent: updated, repository: repository,
            resetThread: previousBackstory != backstory.trimmingCharacters(in: .whitespacesAndNewlines))
        // Computers and browsers no longer listed are told too, by their IDs.
        for note in [ToolAssignmentNote.computers(had: computersBefore, has: computers.selectedIDs(for: updated),
                                                  listed: computers.registry.computers + computersListed),
                     ToolAssignmentNote.browsers(had: browsersBefore, has: browsers.selectedIDs(for: updated),
                                                 listed: browsers.registry.browsers + browsersListed)].compactMap({ $0 }) {
            runtime.wake(updated.id, note: note, repository: repository)
        }
        agentBeingEdited = nil
        refreshAppShortcuts()
        // People on each Hub, by the folder this Mac keeps it in, talk to it there while it runs here.
        for hub in sharingHubs(forLocalAgent: updated.id) {
            guard let people = sharedOnHubs?[hub.pairing.directory], people != Set(hub.hosting.sharedWith(agent: updated.id)) else { continue }
            Task {
                do { try await hub.hosting.share(updated, with: Array(people)) }
                catch { errorMessage = error.localizedDescription }
            }
        }
        return true
    }

    /// Every kind of assignment read again from disk, after a checkpoint put the files back.
    private func reloadAssignments() throws {
        try connectionsController.reloadAssignments(); try computers.reloadAssignments(); try browsers.reloadAssignments()
        try calendars.reloadAssignments(); try reminders.reloadAssignments(); try imageGeneration.reloadAssignments()
    }

    private func startAgentServicesAfterSave() {
        errorMessage = nil
        guard connectsServices else { return }
        startLocalResources()
        do { try messenger.start(agents: agents) }
        catch { errorMessage = "Bot settings were saved, but Messenger could not start: \(error.localizedDescription)" }
        do { try tools.start(agents: toolAgents) }
        catch { errorMessage = "Bot settings were saved, but tools could not start: \(error.localizedDescription)" }
    }

    private func startLocalResources() {
        let local = localAgents
        computers.start(agents: local)
        browsers.start(agents: local)
        applets.start(agents: local)
        connectionsController.start(agents: agents)
    }

    private var toolAgents: [ToolBridgeAgent] {
        localAgents.map { ToolBridgeAgent(id: $0.id, workspace: repository.directory(for: $0)) }
    }

    func backstory(for agent: AgentRecord) -> String {
        do {
            return try repository.loadAgentBackstory(agent)
        } catch {
            errorMessage = error.localizedDescription
            return ""
        }
    }

    func harnessProfile(for agent: AgentRecord) -> UUID? {
        validHarnessProfile(try? repository.loadAgentHarnessProfile(agent), harnessIdentifier: agent.harnessIdentifier ?? "")
    }

    private func validHarnessProfile(_ id: UUID?, harnessIdentifier: String) -> UUID? {
        harnessProfiles.validProfile(id, harnessIdentifier: harnessIdentifier)
    }

    /// Bots on a deleted profile return to the default profile, never to another account.
    func deleteHarnessProfile(_ profile: HarnessProfile) {
        do {
            try removeHarnessProfile(profile)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func folders(for agent: AgentRecord) -> [AgentFolder] {
        do {
            return try repository.loadAgentFolders(agent)
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    /// The bots a group kept on `hub` may have, or on this Mac when nil. Either may also have the other's bots where
    /// the Hub takes part in groups across machines. A group is made in a space, so the shown space's bots come first.
    func groupCandidates(on hub: HubMirror?) -> [AgentRecord] {
        let candidates: [AgentRecord]
        if let hub {
            // A Hub's group may also have this Mac's own bots, which run here and take part from here.
            let hubs: [AgentRecord] = agents.filter { hub.localAgentIDs.contains($0.id) && hub.owner(ofAgent: $0.id) == nil }
            let here: [AgentRecord] = hub.hostsGroupMembers ? agents.filter { runsHere($0.id) && $0.archivedAt == nil } : []
            candidates = hubs + here
        } else {
            // A group here may also have a Hub's bots, which run there and take part from there.
            let here = localAgents
            let lent: [AgentRecord] = hubMirrors.filter(\.hostsGroupMembers).flatMap { hub in
                agents.filter { hub.localAgentIDs.contains($0.id) && hub.owner(ofAgent: $0.id) == nil && $0.archivedAt == nil }
            }
            candidates = here + lent
        }
        guard let space = shownSpaceConversationIDs else { return candidates }
        let inSpace = Set(conversations.filter { $0.kind == .direct && space.contains($0.id) }.flatMap(\.participantIDs))
        return candidates.filter { inSpace.contains($0.id) } + candidates.filter { !inSpace.contains($0.id) }
    }

    /// Where each of `agents` runs, for a list to add them to a group from: labelled only when they run in more than
    /// one place, this Mac, a Hub or another of the person's Macs.
    func origins(of agents: [AgentRecord]) -> [UUID: String] {
        BotOrigins.labels(Dictionary(agents.map { ($0.id, place(of: $0.id)) }) { first, _ in first })
    }

    func place(of agentID: UUID) -> String {
        if let hub = hubMirror(forAgent: agentID) { return hub.pairing.hub?.name ?? "Noodle Hub" }
        return hubMirrors.lazy.compactMap { $0.device(running: agentID) }.first ?? "This Mac"
    }

    /// A group kept on this Mac takes bots from one Hub at most, which keeps its copy of the group for them.
    private func checkOneHub(_ participantIDs: Set<UUID>) throws {
        let hubs = Set(participantIDs.compactMap { hubMirror(forAgent: $0).map(ObjectIdentifier.init) })
        guard hubs.count > 1 else { return }
        throw LinkError("A group on this Mac can have bots from one Noodle Hub only.")
    }

    /// Gives each Hub's copy of the groups kept here that its bots are in the group as it now is; what the Hub refuses
    /// is said.
    private func relayKeptGroups() {
        for mirror in hubMirrors {
            Task {
                await mirror.reconcileLocalGroups()
                if let error = mirror.error { errorMessage = error }
            }
        }
    }

    /// A group's folders reach its bots' sandbox only when they launch.
    private func restartBots(_ ids: Set<UUID>) {
        for agent in agents where ids.contains(agent.id) { runtime.restart(agent: agent, repository: repository) }
    }

    func createGroup(named name: String, publicDescription: String, participantIDs: Set<UUID>, folders: [AgentFolder] = [],
                     background: BackgroundSelection? = nil, on hub: HubMirror? = nil,
                     archiveSchedule: LinkGroupArchiveSchedule? = nil) -> Bool {
        if let hub {
            creationSheet = nil
            Task {
                do {
                    let conversation = try await hub.createGroup(named: name, publicDescription: publicDescription,
                                                                 agentIDs: Array(participantIDs), archiveSchedule: archiveSchedule)
                    openCreatedConversation(conversation, background: background)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return true
        }
        do {
            try checkOneHub(participantIDs)
            let conversation = try repository.createGroup(
                named: name,
                publicDescription: publicDescription,
                participantIDs: Array(participantIDs),
                existingAgents: agents,
                folders: folders,
                archiveSchedule: archiveSchedule
            )
            relayKeptGroups()
            conversations.insert(conversation, at: 0)
            restartBots(BotConversation.botsWithChangedFolders(from: nil, to: conversation))
            AccessLog.groupFoldersChanged(from: nil, to: conversation) { id in agents.first { $0.id == id }?.displayName }
            messagesByConversation[conversation.id] = try repository.loadMessages(conversationID: conversation.id)
            attachmentsByConversation[conversation.id] = []
            openCreatedConversation(conversation, background: background)
            creationSheet = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Makes a bot one of this Mac's own groups' lead, or leaves the group without one. A Hub's group takes its lead
    /// with the rest of its edit.
    private func setLead(_ agentID: UUID?, of conversation: BotConversation) {
        do {
            let updated = try repository.setGroupLead(conversationID: conversation.id, agentID: agentID, existingAgents: agents)
            if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
                conversations[index] = updated
                conversations.sort { $0.updatedAt > $1.updatedAt }
            }
            messagesByConversation[conversation.id] = try repository.loadMessages(conversationID: conversation.id)
            runtime.notify(participants(for: updated), repository: repository)
            relayKeptGroups()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateGroup(
        _ conversation: BotConversation,
        named name: String,
        publicDescription: String,
        participantIDs: Set<UUID>,
        lead: UUID?? = nil,
        folders: [AgentFolder]? = nil,
        archiveSchedule: LinkGroupArchiveSchedule? = nil
    ) -> Bool {
        // Left out, the lead stays as it is.
        let lead = lead ?? conversation.lead
        if let hub = hubMirror(forConversation: conversation.id) {
            groupBeingEdited = nil
            Task {
                do {
                    try await hub.updateGroup(conversation.id, named: name, publicDescription: publicDescription,
                                              agentIDs: Array(participantIDs), lead: lead, archiveSchedule: archiveSchedule)
                    refreshAppShortcuts()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return true
        }
        do {
            try checkOneHub(participantIDs)
            let updated = try repository.updateGroup(
                conversationID: conversation.id,
                named: name,
                publicDescription: publicDescription,
                participantIDs: Array(participantIDs),
                existingAgents: agents,
                folders: folders,
                archiveSchedule: archiveSchedule
            )
            try groupEdited(from: conversations.first { $0.id == conversation.id } ?? conversation, to: updated)
            if updated.lead != lead { setLead(lead, of: updated) }
            groupBeingEdited = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// After a group's edit is saved, by the person or by its lead: its bots learn of it, as a new member does.
    private func groupEdited(from before: BotConversation, to updated: BotConversation) throws {
        if let index = conversations.firstIndex(where: { $0.id == updated.id }) {
            conversations[index] = updated
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        restartBots(BotConversation.botsWithChangedFolders(from: before, to: updated))
        AccessLog.groupFoldersChanged(from: before, to: updated) { id in agents.first { $0.id == id }?.displayName }
        relayKeptGroups()
        let wake = BotConversation.editWakesMembers(from: before, to: updated)
        if wake || before.archiveAt != updated.archiveAt {
            messagesByConversation[updated.id] = try repository.loadMessages(conversationID: updated.id)
        }
        if wake { runtime.notify(participants(for: updated), repository: repository) }
        refreshAppShortcuts()
    }

    @discardableResult
    func delete(_ conversation: BotConversation) -> Bool {
        let agent = conversation.kind == .direct
            ? participants(for: conversation).first
            : nil

        if let agent, let mirror = hubMirror(forAgent: agent.id) {
            Task {
                do {
                    try await mirror.deleteBot(localAgentID: agent.id)
                    drafts.clear(conversation.id)
                    if selectedConversationID == conversation.id { selectedConversationID = nil }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            agentBeingEdited = nil
            return true
        }

        if agent == nil, let hub = hubMirror(forConversation: conversation.id) {
            Task {
                do {
                    try await hub.deleteGroup(conversation.id)
                    drafts.clear(conversation.id)
                    if selectedConversationID == conversation.id { selectedConversationID = nil }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            groupBeingEdited = nil
            return true
        }

        do {
            if let agent {
                try runtime.deleteAgent(agent, repository: repository)
                approvals.endGrants(of: agent.id)
            } else {
                try runtime.deleteGroup(conversation, members: agents.filter { runsHere($0.id) }, repository: repository)
                relayKeptGroups()
            }

            drafts.clear(conversation.id)
            if selectedConversationID == conversation.id {
                selectedConversationID = nil
            }
            reload()
            agentBeingEdited = nil
            groupBeingEdited = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deletionMessage(for conversation: BotConversation) -> String {
        ConversationDeletion.message(name: title(for: conversation), isDirect: conversation.kind == .direct)
    }

    @ObservationIgnored lazy var voiceCalls = VoiceCallController(
        router: VoiceCallRouter(local: runtime, isOnHub: { [weak self] in self?.hubMirror(forAgent: $0) != nil },
                                openHubCall: { [weak self] agentID, setup in
            guard let mirror = self?.hubMirror(forAgent: agentID) else { throw VoiceCallUnavailable() }
            return try await mirror.openCall(in: setup.conversationID, answering: setup.answeredCallID)
        }, makePeer: { [weak self] in self?.makeCallPeer() ?? VoiceCallPeer() }),
        makeMedia: { EngineVoiceCallMedia() }, report: { [weak self] in self?.errorMessage = $0 },
        record: { [weak self] in self?.recordVoiceCall($0) },
        finish: { [weak self] in self?.finishVoiceCall($0, messageID: $1, endedAt: $2) })

    /// Connects calls to bots here to their voice service; tests pass their own.
    @ObservationIgnored var makeCallPeer: @MainActor () -> any VoiceCallPeering = { VoiceCallPeer() }

    private func recordVoiceCall(_ call: VoiceCallController.Call) -> UUID? {
        // A Hub keeps its bots' calls and sends the card here like any message.
        guard runsHere(call.agentID) else { return nil }
        do {
            let message = try repository.recordVoiceCall(agentID: call.agentID, conversationID: call.conversationID)
            markConversationRead(call.conversationID)
            messagesByConversation[call.conversationID, default: []].append(message)
            if let index = conversations.firstIndex(where: { $0.id == call.conversationID }) {
                conversations[index].updatedAt = message.createdAt
                conversations.sort { $0.updatedAt > $1.updatedAt }
            }
            sendToHub(call.conversationID)
            return message.id
        } catch {
            errorMessage = "Could not add the call to the conversation: \(error.localizedDescription)"
            return nil
        }
    }

    /// Says in the bot's own conversation which harness it continues on.
    private func postHarnessSwitch(_ line: String, agentID: UUID) {
        do {
            guard let message = try repository.appendNotice(line, toAgent: agentID) else { return }
            messagesByConversation[message.conversationID, default: []].append(message)
            sendToHub(message.conversationID)
        } catch {
            errorMessage = "Could not add the harness change to the conversation: \(error.localizedDescription)"
        }
    }

    private func finishVoiceCall(_ call: VoiceCallController.Call, messageID: UUID, endedAt: Date) {
        do {
            let message = try repository.finishVoiceCall(messageID: messageID, conversationID: call.conversationID,
                                                         lines: call.lines, endedAt: endedAt)
            if let index = messagesByConversation[call.conversationID]?.firstIndex(where: { $0.id == messageID }) {
                messagesByConversation[call.conversationID]?[index] = message
            }
            sendToHub(call.conversationID)
        } catch {
            errorMessage = "Could not save the call's transcript: \(error.localizedDescription)"
        }
    }

    /// A voice from another harness is dropped rather than kept for a harness that cannot use it.
    private func validVoice(_ voice: String?, harnessIdentifier: String) -> String? {
        HarnessProvider(rawValue: harnessIdentifier)?.validVoice(voice)
    }

    @ObservationIgnored var voiceGuesser: any VoicePresentationGuessing = AppleVoicePresentationGuesser()

    func voice(for agent: AgentRecord) -> String? { try? repository.loadAgentVoice(agent) }

    /// Reads every bot's budget from its agent.json, so one changed elsewhere applies too.
    private func reloadBudgets() {
        budgets.onChange = { [weak self] in self?.applyBudgets() }
        budgets.load(agents, repository: repository)
        applyBudgets()
    }

    /// Holds the bots out of budget and starts again those that may continue.
    private func applyBudgets() {
        start(budgets.applyHolds(to: runtime))
    }

    /// Holds the suspended bots here and starts again those whose suspension ended. It only compares
    /// dates, so it can run every second.
    private func applySuspensions() {
        start(runtime.hold(AgentRecord.suspensions(of: agents.filter { runsHere($0.id) }), for: .suspension))
    }

    /// Starts again the bots no hold keeps any more.
    private func start(_ released: Set<UUID>) {
        // Until then, startAgents starts them with everyone else.
        guard agentsStarted, !released.isEmpty else { return }
        for agent in agents where released.contains(agent.id) && runsHere(agent.id) && agent.archivedAt == nil {
            runtime.start(agent: agent, repository: repository)
        }
    }

    /// Suspends the bot until then, or unsuspends it when nil. It finishes a turn under way, then
    /// takes no new one; messages wait for it. A Hub's bot is suspended there, for all its owner's devices.
    func setSuspended(until: Date?, agentID: UUID) {
        if let mirror = hubMirror(forAgent: agentID) {
            Task {
                do {
                    try await mirror.setSuspended(until: until, localAgentID: agentID)
                    reloadAgentRecord(agentID)
                } catch { errorMessage = error.localizedDescription }
            }
            return
        }
        do {
            let updated = try repository.setAgentSuspended(until: until, agentID: agentID)
            if let index = agents.firstIndex(where: { $0.id == agentID }) { agents[index] = updated }
            applySuspensions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Stop: ends the turn the bot is working on and says so in its conversation. It keeps its session, goes
    /// back to idle, and its unread messages wait for its next turn. A Hub's bot is stopped there.
    func stop(agentID: UUID) {
        if let mirror = hubMirror(forAgent: agentID) {
            Task {
                do { try await mirror.stop(localAgentID: agentID) } catch { errorMessage = error.localizedDescription }
            }
            return
        }
        guard let agent = agents.first(where: { $0.id == agentID }),
              runtime.stopTurn(agent: agent, repository: repository) else { return }
        do {
            guard let message = try repository.appendStopNotice(agentID: agentID) else { return }
            messagesByConversation[message.conversationID, default: []].append(message)
            sendToHub(message.conversationID)
        } catch {
            errorMessage = "Could not add the stop to the conversation: \(error.localizedDescription)"
        }
    }

    /// Reads one bot's record again after its Hub changed the copy here.
    private func reloadAgentRecord(_ id: UUID) {
        guard let updated = try? repository.loadAgents().first(where: { $0.id == id }),
              let index = agents.firstIndex(where: { $0.id == id }) else { return }
        agents[index] = updated
    }

    /// Sets how many tokens the bot may use per period, or lets it use any number when nil. It applies
    /// straight away, to tokens already used in the period too, unless they were used before a reset.
    func setBudget(_ limit: TokenLimit?, for agent: AgentRecord) {
        do { try budgets.setLimit(limit, for: agent, repository: repository) } catch { errorMessage = error.localizedDescription }
    }

    func resetBudget(for agent: AgentRecord) {
        do { try budgets.reset(agent, repository: repository) } catch { errorMessage = error.localizedDescription }
    }

    /// What a bot with this name sounds like until a voice is chosen for it.
    func defaultVoice(forBotNamed name: String, harnessIdentifier: String) async -> String? {
        // A harness a Hub lends speaks with the same voices.
        await BotVoice.fitting(name: name, harnessIdentifier: HubHarnessChoice(identifier: harnessIdentifier)?.provider ?? harnessIdentifier,
                               guesser: voiceGuesser)
    }

    /// The face a new bot wears until one is chosen for it: `current` while that still suits the name,
    /// otherwise one no other bot wears. Names the generator made need no guess.
    func fittingFace(forBotNamed name: String, current: Data?) async -> Data? {
        let presentation = await voiceGuesser.facePresentation(ofName: name)
        return BotFaces.fitting(presentation, current: current, avoiding: Set(agents.compactMap(\.avatarImageData)))
    }

    /// Gives each of this Mac's own bots that nobody chose an icon for a face, once. The copies of a Hub's bots get
    /// theirs from that Hub; a bot this Mac runs and shares through a Hub shows people there the face it gets here.
    /// Runs in the background, one round at a time so no two give the same face.
    @discardableResult
    func giveFaces() -> Task<Void, Never> {
        let previous = givingFaces
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let guesser = self.voiceGuesser
            // Asked of the mirrors, which know a bot of their Hub's from the moment they copy it.
            let given = await self.repository.giveFaces(
                where: { id in !self.hubMirrors.contains { $0.remoteAgentIDs.contains(id) } },
                choosing: { await guesser.faces(for: $0, avoiding: $1) })
            guard !given.isEmpty else { return }
            for bot in given {
                if let index = self.agents.firstIndex(where: { $0.id == bot.id }) {
                    self.agents[index].avatarImageData = bot.avatarImageData
                }
            }
            self.refreshAppShortcuts()
            self.thisMac.hub?.bots.picturesChanged(of: given.map(\.id))
        }
        givingFaces = task
        return task
    }
    @ObservationIgnored private var givingFaces: Task<Void, Never>?

    /// The card of the call in progress in a conversation. A Hub's card arrives once the call
    /// connects, so until then it is the newest call there still going.
    func liveCallCardID(in conversationID: UUID) -> UUID? {
        guard let call = voiceCalls.call, call.conversationID == conversationID else { return nil }
        return call.messageID ?? messages(in: conversationID).last { $0.call != nil && $0.call?.endedAt == nil }?.id
    }

    /// Calls are one-to-one with a bot whose harness has voices: on this Mac, or on a Hub, which
    /// says so for each bot, shared ones included. The bot need not be running: calling starts it.
    func voiceCallTarget(for conversation: BotConversation) -> AgentRecord? {
        guard conversation.kind == .direct, let agent = participants(for: conversation).first else { return nil }
        if let mirror = hubMirror(forAgent: agent.id) { return mirror.canCall(agent: agent.id) ? agent : nil }
        guard runsHere(agent.id), agent.hasCallVoices else { return nil }
        return agent
    }

    /// Whether a call can start now. A bot on this Mac starts for it; one on a Hub must be running there already.
    func canCallNow(in conversation: BotConversation) -> Bool {
        guard let agent = voiceCallTarget(for: conversation) else { return false }
        return hubMirror(forAgent: agent.id)?.canCallNow(agent: agent.id) ?? true
    }

    func startVoiceCall(in conversation: BotConversation, media: (any VoiceCallMedia)? = nil, answeredCallReason: String? = nil,
                        answeredCallID: UUID? = nil) {
        guard let agent = voiceCallTarget(for: conversation) else { return }
        // Answering a call the bot placed needs no check: it is running to have placed it.
        guard answeredCallID != nil || canCallNow(in: conversation) else { return }
        let personName = (try? repository.loadAgentOwner(agent))?.name ?? "User"
        guard !runsHere(agent.id) else {
            return voiceCalls.startLocal(agent, conversationID: conversation.id, messages: messages(for: conversation),
                                         personName: personName, runtime: runtime, repository: repository, guesser: voiceGuesser,
                                         answeredCallReason: answeredCallReason, answeredCallID: answeredCallID, media: media)
        }
        // A Hub starts its bot and picks its voice itself.
        voiceCalls.start(agentID: agent.id, conversationID: conversation.id, voice: nil, personName: personName,
                         recentLines: VoiceCallLine.recent(messages(for: conversation)), answeredCallReason: answeredCallReason,
                         answeredCallID: answeredCallID, media: media)
    }

    /// There is one call at a time, so this ends it from any window; otherwise it calls the conversation's bot.
    func toggleVoiceCall(in conversationID: UUID?, media: (any VoiceCallMedia)? = nil) {
        if voiceCalls.call != nil { return voiceCalls.hangUp() }
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return }
        startVoiceCall(in: conversation, media: media)
    }

    func sendVoiceMessage(from url: URL, voice: VoiceMessage, to conversationID: UUID) throws {
        flushDrafts()
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let attachment = try repository.importAttachment(from: url, into: conversationID, mediaType: "audio/x-caf", voice: voice)
        attachmentsByConversation[conversationID, default: []].append(attachment)
        // Staged files usually relate to what was said, so they travel with the recording.
        let staged = pendingAttachments(for: conversationID)
        let message = try PersonMessage.send("", files: staged + [attachment], voice: voice, to: conversation,
                                             members: participants(for: conversation), runtime: runtime, repository: repository)
        drafts[conversationID].attachments = []
        markConversationRead(conversationID)
        messagesByConversation[conversationID, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[index].updatedAt = message.createdAt
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        // The text draft is independent and remains untouched.
        voiceCalls.shared(in: conversationID, body: voice.transcript ?? VoiceMessage.messageBody,
                          attachmentNames: staged.map(\.originalFilename))
        sendToHub(conversationID)
    }

    func sendDraft() {
        guard let selectedConversationID else { return }
        sendDraft(to: selectedConversationID)
    }

    func sendDraft(to conversationID: UUID, interrupt: Bool = false) {
        flushDrafts()
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return }
        guard canSendDraft(to: conversationID) else { return }
        let body = draft(for: conversationID).trimmingCharacters(in: .whitespacesAndNewlines)
        let pendingAttachments = pendingAttachments(for: conversationID)

        do {
            let message = try PersonMessage.send(body, files: pendingAttachments, to: conversation,
                                                 members: participants(for: conversation), runtime: runtime, repository: repository,
                                                 interrupt: interrupt)
            markConversationRead(conversation.id)
            messagesByConversation[conversation.id, default: []].append(message)

            if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
                conversations[index].updatedAt = message.createdAt
                conversations.sort { $0.updatedAt > $1.updatedAt }
            }

            drafts.clear(conversation.id)
            contextFields.grant(attachments: pendingAttachments.map(\.id), to: conversation.participantIDs)
            voiceCalls.shared(in: conversation.id, body: body, attachmentNames: pendingAttachments.map(\.originalFilename))
            sendToHub(conversation.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Sends a file on to another bot or group as one message from the person, with the comment as its
    /// words, as if they had attached it there. What is being written there stays as it is. A conversation
    /// on a Noodle Hub gets the copy as any file sent there: the Hub keeps each conversation's files apart,
    /// so it goes up again from this Mac.
    @discardableResult
    func forward(_ attachment: ConversationAttachment, to conversationID: UUID, comment: String) throws -> ChatMessage {
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let (copy, message) = try repository.forward(attachment, to: conversationID, comment: comment)
        attachmentsByConversation[conversationID, default: []].append(copy)
        let body = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        messagesByConversation[conversationID, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
            conversations[index].updatedAt = message.createdAt
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        runtime.notify(participants(for: conversation), in: conversation, body: body, repository: repository)
        voiceCalls.shared(in: conversationID, body: body, attachmentNames: [copy.originalFilename])
        sendToHub(conversationID)
        return message
    }

    func canPoke(_ conversation: BotConversation) -> Bool {
        Poke.isOffered(lastMessage: messagesByConversation[conversation.id]?.last?.body, unavailable: composerUnavailableReason(for: conversation) != nil)
    }

    /// Asks a bot, or a group, how it is getting on, without opening the conversation.
    func poke(_ conversation: BotConversation) {
        guard canPoke(conversation) else { return }
        do { try sendCommand(Poke.message, to: conversation.id) } catch { errorMessage = error.localizedDescription }
    }

    /// Sends a message from outside the conversation, such as a Shortcut's. Its files are copied into the
    /// conversation as dropped ones are, but go with this message alone: what is being written there stays as it is.
    @discardableResult
    func sendCommand(_ command: String, files: [AttachmentTransferPayload] = [], to conversationID: UUID) throws -> ChatMessage {
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let attachments = try files.map { try storeAttachment($0, in: conversationID) }
        let message = try PersonMessage.send(command, files: attachments, to: conversation,
                                             members: participants(for: conversation), runtime: runtime, repository: repository)
        // As a typed message: a call in this conversation hears it.
        voiceCalls.shared(in: conversation.id, body: message.body, attachmentNames: attachments.map(\.originalFilename))
        markConversationRead(conversation.id)
        messagesByConversation[conversation.id, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[index].updatedAt = message.createdAt
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        sendToHub(conversation.id)
        return message
    }

    func messages(for conversation: BotConversation) -> [ChatMessage] { messages(in: conversation.id) }

    private func messages(in conversationID: UUID) -> [ChatMessage] {
        messageRevisions.read(conversationID)
        return messageStorage[conversationID, default: []]
    }

    /// Unchanged arrays share their storage, which spares comparing their messages one by one.
    private static func same(_ a: [ChatMessage]?, _ b: [ChatMessage]?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            guard a.count == b.count else { return false }
            let shared = a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } }
            return shared || a == b
        default: return false
        }
    }

    func transcriptViewport(for conversation: BotConversation) -> TranscriptViewport {
        transcriptPositions.viewport(for: conversation.id)
            .restored(availableMessageIDs: Set(messages(for: conversation).map(\.id)))
    }

    func saveTranscriptViewport(_ viewport: TranscriptViewport, for conversationID: UUID) {
        guard conversations.contains(where: { $0.id == conversationID }) else { return }
        do { try transcriptPositions.save(viewport, for: conversationID) }
        catch { errorMessage = "Could not save the conversation’s reading position: \(error.localizedDescription)" }
    }

    func viewedPatchFiles(_ attachment: ConversationAttachment) -> Set<String> {
        patchReviewState.viewed(attachment)
    }

    func saveViewedPatchFiles(_ paths: Set<String>, for attachment: ConversationAttachment) {
        do { try patchReviewState.save(paths, for: attachment) }
        catch { errorMessage = "Could not save which files you viewed: \(error.localizedDescription)" }
    }

    func hasUnreadMessages(in conversation: BotConversation) -> Bool {
        hasUnreadMessages(inConversation: conversation.id)
    }

    func hasUnreadMessages(inConversation id: UUID) -> Bool {
        unreadRevisions.read(id)
        return unreadIDs.contains(id)
    }

    /// The unread conversations the Dock counts: muted groups are left out, and a group in Mentions only counts once
    /// a reply names the person.
    var badgedConversationIDs: Set<UUID> {
        unread.badged(notifications(of:))
    }

    /// Conversations waiting to be read, and calls waiting for the person's approval.
    func updateDockBadge() {
        let count = badgedConversationIDs.count + approvals.pendingCount
        NSApplication.shared.dockTile.badgeLabel = count == 0 ? nil : String(count)
    }

    /// Where a held call shows, how it is decided, and who hears of it.
    private func connectApprovals() {
        approvals.agent = { [weak self] id in self?.agents.first { $0.id == id } }
        approvals.load = { [repository] id in (try? repository.currentApprovals(agentID: id)) ?? [] }
        approvals.decide = { [weak self] approval, agent, approve in
            guard let self else { return approval }
            // A bot on a Hub holds its calls there, which runs them and tells the bot.
            if let mirror = self.hubMirror(forAgent: agent.id) {
                try await mirror.decideApproval(approval.id, localAgentID: agent.id, approve: approve)
                var decided = approval
                decided.state = approve ? .running : .declined
                return decided
            }
            return try await self.tools.decide(approval: approval.id, of: agent.id, approve: approve, by: self.ownerName(),
                                               repository: self.repository)
        }
        approvals.person = { [weak self] in self?.ownerName() ?? "" }
        // A bot on a Hub holds its calls there, where this Mac's grants cannot run them.
        approvals.canGrant = { [weak self] id in self?.hubMirror(forAgent: id) == nil }
        approvals.withdrawNotification = { AgentNotifications.withdrawApproval($0) }
        approvals.onPending = { approval, agent in AgentNotifications.postApproval(approval, from: agent) }
        approvals.onDecided = { [weak self] approval, agent in
            guard let self, self.hubMirror(forAgent: agent.id) == nil else { return }
            self.runtime.wake(agent.id, note: approval.outcomeNote, repository: self.repository)
        }
        approvals.onCountChanged = { [weak self] in self?.updateDockBadge() }
        approvals.onError = { [weak self] in self?.errorMessage = $0 }
        // The owner's devices this Mac serves list a bot's held calls with it, and can decide them.
        approvals.onAgentChanged = { [weak self] id in self?.thisMac.hub?.bots.approvalsChanged(of: id) }
        thisMac.decideApproval = { [weak self] id, agent, approve in
            guard let self else { throw AgentApprovalError("Noodle is closing.") }
            return try await self.approvals.settle(id, of: agent, approve: approve)
        }
        thisMac.approvalGranting = approvals.granting
    }

    /// Explicit answers are delivered directly. A decision made in Settings, a
    /// withdrawal, or an expiry is claimed once by the Mac or its personal Hub.
    func reconcileToolRequests(now: Date = Date()) async {
        guard agentsStarted else { return }
        let local = agents.filter { $0.archivedAt == nil && runsHere($0.id) }.map(\.id)
        let notices = await Task.detached(priority: .utility) { [repository] in
            local.flatMap { (try? repository.reconcileToolRequests(agentID: $0, now: now)) ?? [] }
        }.value
        for request in notices { await deliverToolAnswer(request) }
    }

    /// A grant already wakes the bot with the answer. Still rewrite its workspace,
    /// and keep the ordinary skill wake for unrelated changes.
    func shouldWakeForSkills(_ id: UUID, names: [String]) -> Bool {
        guard !names.isEmpty else { return true }
        let records = connectionsController.registry.assigned(to: id).filter { names.contains($0.skillName) }
        guard !records.isEmpty else { return true }
        let finishing = answeringTools.values.filter { $0.botID == id }
        let waiting = messagesByConversation.values.lazy.flatMap { $0 }.compactMap(\.toolRequest)
            .filter { $0.botID == id && $0.state == .waiting && $0.expiresAt > Date() }
        let answered = records.filter { record in
            finishing.contains { $0.accepts(record) } || waiting.contains { $0.accepts(record) }
        }
        return !Set(names).isSubset(of: Set(answered.map(\.skillName)))
    }

    func deliverToolAnswer(_ request: ToolRequest) async {
        thisMac.hub?.bots.publishToolRequest(request)
        if request.state == .connected { answeringTools[request.id] = request }
        defer { answeringTools[request.id] = nil }
        refreshTranscripts()
        guard request.state != .withdrawn && request.state != .waiting else { return }
        if request.state == .connected { await tools.synchronizeSkills().value }
        guard runsHere(request.botID) else { return }
        runtime.wake(request.botID, note: request.outcomeNote, repository: repository)
    }

    // MARK: Private shares

    private func connectPrivateShares() {
        privateShares.connect(messenger: messenger, thisMac: thisMac) { [weak self] id, note in
            guard let self else { return }
            self.runtime.wake(id, note: note, repository: self.repository)
        }
        privateShares.remote = { [weak self] id in
            self?.hubMirror(forAgent: id).map { mirror in
                .init(shares: mirror.shares[id] ?? [],
                      share: { try await mirror.share($0, localAgentID: id, answering: $1, note: $2, for: $3) },
                      end: { try await mirror.endShare($0, localAgentID: id) })
            }
        }
        privateShares.onShared = { [weak self] message, id in self?.showPrivateShare(message, with: id) }
        privateShares.onError = { [weak self] in self?.errorMessage = $0 }
    }

    /// The bot a conversation can share with privately: the person's own, alone with them.
    func privateSharePartner(in conversation: BotConversation) -> AgentRecord? {
        guard conversation.kind == .direct, conversation.guest == nil, let agent = participants(for: conversation).first,
              !isShared(agent.id) else { return nil }
        return agent
    }

    private func showPrivateShare(_ message: ChatMessage, with agentID: UUID) {
        let id = message.conversationID
        if messagesByConversation[id]?.contains(where: { $0.id == message.id }) != true { messagesByConversation[id, default: []].append(message) }
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].updatedAt = message.createdAt
            conversations.sort { $0.updatedAt > $1.updatedAt }
        }
        if let agent = agents.first(where: { $0.id == agentID }) { runtime.notify([agent], repository: repository) }
    }

    func openConversation(for approval: AgentApproval, of agentID: UUID) {
        if let id = approval.conversationID(in: conversations, agentID: agentID) { selectedConversationID = id }
    }

    func markConversationRead(_ conversationID: UUID?) {
        // Checked first: marking a read one again must not tell everyone watching unread that it changed.
        guard let conversationID, unreadConversationIDs.contains(conversationID) else { return }
        unread.markRead(conversationID)
        persistUnreadConversationIDs()
        shareRead(conversationID)
    }

    /// Tells the person's other devices, through the Hub that shows them the conversation.
    /// A background chosen here: a conversation on a Hub keeps it there, and this Mac's own devices hear of it at once.
    private func shareBackground(_ conversationID: UUID) {
        if let mirror = hubMirror(forConversation: conversationID) {
            Task { await mirror.shareBackground(conversation: conversationID) }
        } else {
            thisMac.hub?.bots.checkForChanges()
        }
    }

    private func reloadBackground(of conversationID: UUID) {
        backgrounds[conversationID] = (try? repository.loadBackground(conversationID: conversationID)) ?? ConversationBackground()
    }

    private func shareRead(_ conversationID: UUID) {
        if let mirror = hubMirror(forConversation: conversationID) {
            Task { await mirror.markRead(conversation: conversationID) }
        } else {
            thisMac.hub?.markRead(conversation: conversationID)
        }
    }

    private func reloadToolsEditedElsewhere() {
        do { try connectionsController.reloadAssignments(); try computers.reloadAssignments(); try browsers.reloadAssignments() }
        catch { errorMessage = error.localizedDescription }
        Task {
            await connectionsController.readSignIns()
            await computers.refresh()
            await browsers.refresh()
        }
    }

    /// Read on another device: the dot goes, unless a bot wrote here since.
    private func readElsewhere(_ conversationID: UUID, upTo: Date) {
        guard unreadConversationIDs.contains(conversationID),
              let messages = try? repository.loadMessages(conversationID: conversationID),
              !messages.contains(where: { if case .agent = $0.author { $0.createdAt > upTo } else { false } }) else { return }
        unread.markRead(conversationID)
        persistUnreadConversationIDs()
    }

    func markSelectedConversationReadIfVisible() {
        guard let selectedConversationID, conversationWindows.isViewing(selectedConversationID) else { return }
        markConversationRead(selectedConversationID)
    }

    func attachments(for message: ChatMessage) -> [ConversationAttachment] {
        let byID = attachmentLookupByConversation[message.conversationID, default: [:]]
        return message.attachments.compactMap { byID[$0] }
    }

    func importAttachment(from url: URL) {
        guard let conversationID = selectedConversation?.id else { return }
        importAttachment(from: url, into: conversationID)
    }

    func importAttachment(from url: URL, into conversationID: UUID) {
        do {
            try importAttachmentFile(from: url, into: conversationID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importAttachments(from providers: [NSItemProvider]) {
        guard let conversationID = selectedConversation?.id else { return }
        importAttachments(from: providers, into: conversationID)
    }

    func importAttachments(from providers: [NSItemProvider], into conversationID: UUID,
                           context: AttachmentTransfer.Context = .drop) {
        Task {
            var firstError: Error?
            for provider in providers {
                do {
                    let payload = try await AttachmentTransfer.load(provider, context: context)
                    guard conversations.contains(where: { $0.id == conversationID }) else { return }
                    switch payload {
                    case .file(let url):
                        try importAttachmentFile(from: url, into: conversationID)
                    case .data(let data, let originalFilename, let mediaType):
                        try importAttachment(
                            data: data,
                            originalFilename: originalFilename,
                            mediaType: mediaType,
                            into: conversationID
                        )
                    }
                } catch {
                    firstError = firstError ?? error
                }
            }
            if let firstError {
                errorMessage = firstError.localizedDescription
            }
        }
    }

    /// Text becomes a file when it's long, or always with `textAsAttachment`.
    func importAttachmentsFromPasteboard(into conversationID: UUID, pasteboard: NSPasteboard = .general,
                                         textAsAttachment: Bool = false) -> Bool {
        guard conversations.contains(where: { $0.id == conversationID }) else { return false }

        return AttachmentTransfer.paste(from: pasteboard, textAsAttachment: textAsAttachment) { payload in
            do {
                drafts[conversationID].attachments.append(try storeAttachment(payload, in: conversationID))
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
    }

    func importPhoto(data: Data, into conversationID: UUID) throws {
        let payload = try AttachmentTransfer.photoPayload(data)
        if case .data(let data, let filename, let mediaType) = payload {
            try importAttachment(data: data, originalFilename: filename, mediaType: mediaType, into: conversationID)
        }
    }

    @discardableResult
    func importCapture(image: CGImage, title: String, region: AttachmentAnnotation.Region?, comment: String,
                       quote: String? = nil, into conversationID: UUID) throws -> ConversationAttachment {
        let saved = try CaptureAttachment.save(image: image, title: title, region: region, comment: comment, quote: quote,
                                               into: conversationID, repository: repository)
        if let source = saved.source { attachmentsByConversation[conversationID, default: []].append(source) }
        attachmentsByConversation[conversationID, default: []].append(saved.attachment)
        drafts[conversationID].attachments.append(saved.attachment)
        return saved.attachment
    }

    private func contextFieldsForSending(_ fields: ContextFieldCapture?, to id: UUID) -> ContextFieldCapture? {
        guard let fields, !fields.fields.isEmpty, !hubMirrors.contains(where: { $0.owns(conversation: id) }) else { return nil }
        return fields
    }

    private func contextComment(_ context: FocusedContext, fields: ContextFieldCapture?) -> String {
        let minutes = Int(ContextFieldGrants.lifetime / 60)
        return context.comment + (fields == nil ? "" : "\nUntil \(minutes) minutes after this is sent, its fields can be filled with the context-fields tool.")
    }

    /// Keep both pictures in memory until Return. The popover displays the same PNG that is saved.
    func editPoint(_ context: FocusedContext, image: CGImage, fields: ContextFieldCapture?, at point: CGPoint,
                   in window: NSWindow, editor: AttachmentPreviewController, into id: UUID) throws {
        guard let region = context.region else { throw WorkspaceError.invalidAttachment }
        let fields = contextFieldsForSending(fields, to: id)
        let file = "Capture — \(CaptureAttachment.filenameTitle(context.title)).png"
        let raw = try CaptureAttachment.png(image)
        let source = ConversationAttachment(conversationID: id, originalFilename: file, storedFilename: file,
                                            mediaType: "image/png", byteCount: Int64(raw.count))
        let attribution = contextComment(context, fields: fields)
        let note = AttachmentAnnotation(source: source, quote: context.quote, comment: attribution, region: region)
        let snapshot = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        let marked = try AnnotationContent.data(for: note, snapshot: snapshot, pointing: true)
        let title = [context.appName, context.windowTitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        var detail: [String] = []
        if context.quote != nil { detail.append("The field’s text is sent too.") }
        if fields != nil { detail.append("Bots can fill this field for \(Int(ContextFieldGrants.lifetime / 60)) minutes after sending.") }
        if detail.isEmpty, let page = context.pageURL { detail.append(page) }
        let preview = AttachmentPreviewController.PointPreview(anchor: point, region: region, png: marked, title: title,
            detail: detail.isEmpty ? nil : detail.joined(separator: "\n"), windowName: context.title, attribution: attribution)
        editor.focusConversationComposer = { NotificationCenter.default.post(name: .focusConversationComposer, object: id) }
        editor.annotateConversation(in: window, source: source, quote: context.quote, point: preview) { [weak self] note, content, source in
            guard let self, self.conversation(withID: id) != nil else { throw WorkspaceError.missingConversation(id) }
            let attachment = try self.saveConversationAnnotation(note, content: content, source: source, sourceData: raw)
            if let fields { self.contextFields.stage(fields, attachment: attachment.id) }
        }
    }

    /// Choose Conversation with Context: one annotation waits in the conversation's message field, sent only with
    /// the person's message. It marks the field on a picture of its window and quotes its text, or, without
    /// a picture, quotes the text alone. The window's fields wait with it: once sent, each bot it went to may
    /// fill them for a while. Bots on a Noodle Hub cannot reach this Mac's windows, so they are not offered that.
    func stageContext(_ context: FocusedContext, screenshot: CGImage?, fields: ContextFieldCapture? = nil, into conversationID: UUID) throws {
        guard conversations.contains(where: { $0.id == conversationID }) else { throw WorkspaceError.missingConversation(conversationID) }
        let fields = contextFieldsForSending(fields, to: conversationID)
        let comment = contextComment(context, fields: fields)
        let attachment: ConversationAttachment
        if let screenshot {
            attachment = try importCapture(image: screenshot, title: context.title, region: context.region ?? .init(x: 0, y: 0, width: 1, height: 1),
                                           comment: comment, quote: context.quote, into: conversationID)
        } else {
            let text = Data((context.quote ?? comment).utf8)
            let filename = "Context — \(CaptureAttachment.filenameTitle(context.title)).txt"
            let source = ConversationAttachment(conversationID: conversationID, originalFilename: filename, storedFilename: filename,
                                                mediaType: "text/plain", byteCount: Int64(text.count))
            let note = AttachmentAnnotation(source: source, quote: context.quote, comment: comment)
            attachment = try saveConversationAnnotation(note, content: Data(note.textRepresentation.utf8), source: source, sourceData: text)
        }
        if let fields { contextFields.stage(fields, attachment: attachment.id) }
    }

    private func importAttachmentFile(from url: URL, into conversationID: UUID) throws {
        drafts[conversationID].attachments.append(try storeAttachment(.file(url), in: conversationID))
    }

    private func importAttachment(
        data: Data,
        originalFilename: String,
        mediaType: String,
        into conversationID: UUID
    ) throws {
        let payload = AttachmentTransferPayload.data(data, originalFilename: originalFilename, mediaType: mediaType)
        drafts[conversationID].attachments.append(try storeAttachment(payload, in: conversationID))
    }

    /// Copies a file into the conversation, ready to be sent there.
    private func storeAttachment(_ payload: AttachmentTransferPayload, in conversationID: UUID) throws -> ConversationAttachment {
        let attachment = try repository.importAttachment(payload, into: conversationID)
        attachmentsByConversation[conversationID, default: []].append(attachment)
        return attachment
    }

    /// Save to the originating draft even if the selected conversation changed.
    func saveAnnotation(_ annotation: AttachmentAnnotation, content: Data, source: ConversationAttachment) throws {
        guard conversations.contains(where: { $0.id == source.conversationID }) else {
            throw WorkspaceError.missingConversation(source.conversationID)
        }
        let attachment = try repository.importAnnotation(annotation, content: content, on: source)
        attachmentsByConversation[source.conversationID, default: []].append(attachment)
        drafts[source.conversationID].attachments.append(attachment)
    }

    @discardableResult
    func saveConversationAnnotation(_ note: AttachmentAnnotation, content: Data,
                                    source: ConversationAttachment, sourceData: Data) throws -> ConversationAttachment {
        let saved = try ConversationAnnotationContent.save(note, content: content, source: source,
            sourceData: sourceData, repository: repository)
        let id = source.conversationID
        attachmentsByConversation[id, default: []].append(contentsOf: [saved.source, saved.attachment])
        drafts[id].attachments.append(saved.attachment)
        return saved.attachment
    }

    func canEditAnnotation(_ attachment: ConversationAttachment) -> Bool {
        drafts.canEditAnnotation(attachment, messages: messages(in: attachment.conversationID))
    }

    func reviseAnnotationComment(_ attachment: ConversationAttachment, comment: String) throws -> ConversationAttachment {
        guard canEditAnnotation(attachment), let annotation = attachment.annotation else { throw WorkspaceError.invalidAttachment }
        let updated = try repository.reviseAnnotationComment(attachment, comment: comment,
            content: AnnotationContent.editedData(for: annotation.replacingComment(comment), originalURL: attachmentFileURL(attachment)))
        let conversationID = updated.conversationID
        if let index = attachmentsByConversation[conversationID, default: []].firstIndex(where: { $0.id == updated.id }) {
            attachmentsByConversation[conversationID]![index] = updated
        } else { attachmentsByConversation[conversationID, default: []].append(updated) }
        if let index = drafts[conversationID].attachments.firstIndex(where: { $0.id == updated.id }) {
            drafts[conversationID].attachments[index] = updated
        }
        return updated
    }

    func removePendingAttachment(_ attachment: ConversationAttachment) {
        do {
            try repository.removeAttachment(attachment)
            drafts[attachment.conversationID].attachments.removeAll { $0.id == attachment.id }
            attachmentsByConversation[attachment.conversationID, default: []].removeAll {
                $0.id == attachment.id
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealAttachment(_ attachment: ConversationAttachment) {
        withDownloadedFile(attachment) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    func copyAttachment(_ attachment: ConversationAttachment) {
        withDownloadedFile(attachment) { [weak self] in self?.copyAttachment(attachment, at: $0) }
    }

    /// Runs `action` with an attachment's file at once, or once it has come down from its Hub.
    func withDownloadedFile(_ attachment: ConversationAttachment, _ action: @escaping @MainActor (URL) -> Void) {
        guard hubKeeping(attachment) != nil else { return action(attachmentFileURL(attachment)) }
        Task {
            guard let url = await downloadedFile(attachment) else { return }
            action(url)
        }
    }

    private func copyAttachment(_ attachment: ConversationAttachment, at url: URL) {
        if !AttachmentDrag.copy(attachment, fileURL: url) { errorMessage = "The attachment could not be copied." }
    }

    func attachmentFileURL(_ attachment: ConversationAttachment) -> URL {
        repository.attachmentFileURL(attachment)
    }

    /// The Hub a file here waits on, when this Mac has not downloaded it yet.
    func hubKeeping(_ attachment: ConversationAttachment) -> HubMirror? {
        guard attachment.url == nil, let mirror = hubMirror(forConversation: attachment.conversationID),
              mirror.isOnHubOnly(attachment) else { return nil }
        return mirror
    }

    /// The file of an attachment, downloaded from its Hub first when only the Hub has it. Nil, with the
    /// error shown, when it cannot be.
    func downloadedFile(_ attachment: ConversationAttachment) async -> URL? {
        guard attachment.url == nil, let mirror = hubMirror(forConversation: attachment.conversationID) else {
            return attachmentFileURL(attachment)
        }
        do {
            return try await mirror.file(for: attachment)
        } catch {
            errorMessage = "\(attachment.originalFilename) could not be downloaded from the Hub: \(error.localizedDescription)"
            return nil
        }
    }

    func refreshTranscripts() {
        do {
            applyTranscriptSnapshot(try Self.loadTranscriptSnapshot(
                from: repository,
                currentConversations: conversations,
                currentMessages: messagesByConversation,
                currentAttachments: attachmentsByConversation,
                currentRevisions: transcriptRevisions
            ))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshTranscriptsInBackground() async {
        let generation = transcriptGeneration
        let repository = repository
        let currentConversations = conversations
        let currentMessages = messagesByConversation
        let currentAttachments = attachmentsByConversation
        let currentRevisions = transcriptRevisions
        do {
            let snapshot = try await Task.detached(priority: .utility) {
                try Self.loadTranscriptSnapshot(
                    from: repository,
                    currentConversations: currentConversations,
                    currentMessages: currentMessages,
                    currentAttachments: currentAttachments,
                    currentRevisions: currentRevisions
                )
            }.value
            guard !Task.isCancelled, generation == transcriptGeneration else { return }
            applyTranscriptSnapshot(snapshot)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    nonisolated private static func loadTranscriptSnapshot(
        from repository: WorkspaceRepository,
        currentConversations: [BotConversation],
        currentMessages: [UUID: [ChatMessage]],
        currentAttachments: [UUID: [ConversationAttachment]],
        currentRevisions: [UUID: TranscriptRevision],
        keepingCurrent: Bool = false
    ) throws -> TranscriptSnapshot {
        let conversations = try repository.loadConversations().filter(\.isShownHere)
        var messages: [UUID: [ChatMessage]] = [:]
        var attachments: [UUID: [ConversationAttachment]] = [:]
        var revisions: [UUID: TranscriptRevision] = [:]
        let conversationIDs = Set(conversations.map(\.id))
        var messagesChanged = Set(currentMessages.keys) != conversationIDs
        var attachmentsChanged = Set(currentAttachments.keys) != conversationIDs
        for conversation in conversations {
            // Kept with the revision it was read at, so the next refresh sees that it changed.
            if keepingCurrent, let current = currentMessages[conversation.id], let files = currentAttachments[conversation.id],
               let revision = currentRevisions[conversation.id] {
                messages[conversation.id] = current
                attachments[conversation.id] = files
                revisions[conversation.id] = revision
                continue
            }
            let revision = TranscriptRevision(of: conversation.id, in: repository)
            revisions[conversation.id] = revision
            if revision.hasSameMessages(as: currentRevisions[conversation.id]),
               let current = currentMessages[conversation.id] {
                messages[conversation.id] = current
            } else {
                messages[conversation.id] = try repository.loadMessages(conversationID: conversation.id)
                messagesChanged = true
            }
            if revision.hasSameAttachments(as: currentRevisions[conversation.id]),
               let current = currentAttachments[conversation.id] {
                attachments[conversation.id] = current
            } else {
                attachments[conversation.id] = try repository.loadAttachments(conversationID: conversation.id)
                attachmentsChanged = true
            }
        }
        return TranscriptSnapshot(
            conversations: conversations,
            messages: messages,
            attachments: attachments,
            conversationsChanged: conversations != currentConversations,
            messagesChanged: messagesChanged,
            attachmentsChanged: attachmentsChanged,
            revisions: revisions
        )
    }

    private func applyTranscriptSnapshot(_ snapshot: TranscriptSnapshot) {
        transcriptRevisions = snapshot.revisions
        guard snapshot.conversationsChanged || snapshot.messagesChanged || snapshot.attachmentsChanged else { return }

        // Read before the new transcripts replace them.
        let arrivals = snapshot.messagesChanged
            ? TranscriptArrivals(before: messagesByConversation.values.joined(), after: snapshot.messages.values.joined(),
                                 conversations: snapshot.conversations)
            : nil

        if snapshot.conversationsChanged {
            conversations = snapshot.conversations
            conversationWindows.retainConversations(Set(conversations.map(\.id)))
        }
        if snapshot.messagesChanged { messagesByConversation = snapshot.messages }
        if snapshot.attachmentsChanged { attachmentsByConversation = snapshot.attachments }
        guard let arrivals else { return }
        do {
            try arrivals.deliver(to: runtime, agents: agents, conversations: snapshot.conversations, repository: repository)
        } catch {
            errorMessage = error.localizedDescription
        }
        registerUnreadMessages(arrivals.messages)
        postNotifications(for: arrivals.messages)
        // What this Mac's own bots said in a group the Hub has goes to the Hub: one kept there, or its copy of one kept here.
        let posted = Set(arrivals.messages.compactMap { message -> UUID? in
            guard case .agent(let id) = message.author, runsHere(id) else { return nil }
            return message.conversationID
        })
        for mirror in hubMirrors where posted.contains(where: { mirror.relays(conversation: $0) }) { Task { await mirror.pushPending() } }
    }

    func participants(for conversation: BotConversation) -> [AgentRecord] {
        conversation.participants(bot: agent(withID:))
    }

    /// Queue only local edits, after saving. A replacement reaches the Hub before the removal.
    private func relayReactions(_ emojis: [String], on message: ChatMessage, part: ReactionPart?) throws {
        refreshTranscripts()
        for mirror in hubMirrors where mirror.relays(conversation: message.conversationID) {
            for emoji in emojis { try mirror.queueReaction(emoji, on: message, part: part) }
            Task { await mirror.pushPending() }
        }
    }

    func toggleReaction(_ emoji: String, on message: ChatMessage, part: ReactionPart? = nil) {
        do {
            try repository.togglePersonReaction(emoji, on: message, part: part)
            try relayReactions([emoji], on: message, part: part)
        } catch { errorMessage = error.localizedDescription }
    }

    func removeReaction(_ emoji: String, on message: ChatMessage, part: ReactionPart? = nil) {
        do {
            try repository.removePersonReaction(emoji, on: message, part: part)
            try relayReactions([emoji], on: message, part: part)
        } catch { errorMessage = error.localizedDescription }
    }

    func background(for conversation: BotConversation?) -> ConversationBackground {
        guard let id = conversation?.id else { return ConversationBackground() }
        return backgrounds[id] ?? ConversationBackground()
    }

    /// Save the background and enclosing settings together. A failed settings
    /// save restores the previous wallpaper without deleting its media.
    func saveSettings(background draft: BackgroundSelection?, for conversation: BotConversation?,
                      saving settings: () -> Bool) -> Bool {
        guard let draft, let conversation else { return settings() }
        struct SettingsSaveFailed: Error {}
        func commit() throws { if !settings() { throw SettingsSaveFailed() } }
        do {
            let saved: ConversationBackground
            if let file = draft.file {
                saved = try repository.setBackground(conversationID: conversation.id, file: file, commit: commit)
            } else {
                saved = try repository.setBackground(conversationID: conversation.id, preset: draft.background.preset, commit: commit)
            }
            backgrounds[conversation.id] = saved
            shareBackground(conversation.id)
            return true
        } catch is SettingsSaveFailed {
            return false // The settings operation already supplied its error.
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// A background chosen while creating a bot or group, applied once its conversation exists.
    private func applyChosenBackground(_ choice: BackgroundSelection?, to conversation: BotConversation?) {
        guard let choice, choice.file != nil || !choice.background.isDefault, let conversation else { return }
        Task {
            do { try await setBackground(choice.background, imageData: nil, file: choice.file, for: conversation) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func setBackground(_ background: ConversationBackground, imageData: Data?, file: PreparedBackgroundFile? = nil, for conversation: BotConversation) async throws {
        let repository = repository
        let saved = try await Task.detached {
            if let file { return try repository.setBackground(conversationID: conversation.id, file: file) }
            if let imageData { return try repository.setBackground(conversationID: conversation.id, imageData: imageData) }
            return try repository.setBackground(conversationID: conversation.id, preset: background.preset)
        }.value
        backgrounds[conversation.id] = saved
        shareBackground(conversation.id)
    }

    /// Use as Background: a picture or shader sent in a conversation becomes the background of each conversation
    /// given, as if chosen in its background editor, else of its own. One that fails says why, and the rest still change.
    func useAttachmentAsBackground(_ attachment: ConversationAttachment, in conversationIDs: [UUID]? = nil) async {
        guard let file = await downloadedFile(attachment) else { return }
        let repository = repository
        let targets = conversationIDs ?? [attachment.conversationID]
        // A shader is checked and compiled once, as one chosen in the background editor is.
        var shader: PreparedBackgroundFile?
        if ShaderSourceFile.isShader(URL(fileURLWithPath: attachment.originalFilename)) {
            do { shader = try await Task.detached { try await PreparedBackgroundFile.prepare(file) }.value }
            catch { errorMessage = error.localizedDescription; return }
        }
        for conversationID in targets {
            do {
                let saved = try await Task.detached { [shader] in
                    if let shader { return try repository.setBackground(conversationID: conversationID, file: shader) }
                    return try repository.setBackground(from: attachment, in: conversationID)
                }.value
                // Keep the action bound to the conversations it was for even if selection changes during decoding.
                backgrounds[conversationID] = saved
                shareBackground(conversationID)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func useAttachmentAsIcon(_ attachment: ConversationAttachment) async {
        guard await downloadedFile(attachment) != nil else { return }
        let repository = repository
        do {
            let updated = try await Task.detached {
                try repository.setAgentIcon(from: attachment)
            }.value
            if let index = agents.firstIndex(where: { $0.id == updated.id }) { agents[index] = updated }
            refreshAppShortcuts()
        } catch { errorMessage = error.localizedDescription }
    }

    func changeReaction(_ emoji: String, to replacement: String, on message: ChatMessage, part: ReactionPart? = nil) {
        do {
            try repository.changePersonReaction(emoji, to: replacement, on: message, part: part)
            try relayReactions([replacement, emoji], on: message, part: part)
        } catch { errorMessage = error.localizedDescription }
    }

    private func refreshAppShortcuts() {
        guard connectsServices else { return }
        NoodleShortcuts.updateAppShortcutParameters()
        publishShareDestinations()
    }

    func publishShareDestinations() {
        guard let inbox = try? SharedInbox.configured() else { return }
        SharedInboxDelivery.publish(conversations.filter { composerUnavailableReason(for: $0) == nil }, to: inbox) { title(for: $0) }
    }

    func processSharedInbox() async {
        guard let inbox = try? SharedInbox.configured() else { return }
        await sharedInbox.deliver(from: inbox, repository: repository, delivered: { message in
            refreshTranscripts()
            if let conversation = conversations.first(where: { $0.id == message.conversationID }) {
                runtime.notify(participants(for: conversation), in: conversation, body: message.body, repository: repository)
            }
        }, problem: { errorMessage = $0 })
    }

    private func registerUnreadMessages(_ messages: [ChatMessage]) {
        guard !messages.isEmpty else { return }

        var state = unread
        let viewed = state.register(messages, isViewing: conversationWindows.isViewing, mentionName: mentionName(in:))
        // Read as it arrived, so the person's other devices show it read too.
        viewed.forEach(shareRead)
        guard state != unread else { return }
        unread = state
        persistUnreadConversationIDs()
    }

    private func persistUnreadConversationIDs() {
        do {
            try unread.save(to: repository)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func postNotifications(for messages: [ChatMessage]) {
        guard connectsServices else { return }
        // A muted group is silent, and one in Mentions only speaks up only for the person's name.
        AgentNotifications.post(replies: messages.filter(notifies),
                                agent: { id in self.agents.first { $0.id == id } },
                                conversation: { id in self.conversations.first { $0.id == id } })
    }

    func title(for conversation: BotConversation) -> String {
        conversation.title(among: participants(for: conversation))
    }

    /// What a bot or group is about, as searches find it: a bot's description lives with the bot, where Edit Bot and
    /// the Hub save it, and a group's with the group.
    func publicDescription(for conversation: BotConversation) -> String {
        if conversation.kind == .direct, let about = participants(for: conversation).first?.publicDescription {
            return about
        }
        return conversation.publicDescription ?? ""
    }

    /// What was last said, by the person or a bot; the app's own notices, such as a bot being back on its first
    /// harness, are left out.
    func preview(for conversation: BotConversation) -> String {
        guard let message = messages(for: conversation).last(where: { $0.author != .system }) else { return "No messages yet" }
        // An answer changes the card state without changing the message ID or fallback text.
        if message.toolRequest != nil { return ConversationRowDetail.latestMessage(in: [message]) }
        if let cached = previewTexts[conversation.id], cached.messageID == message.id, cached.body == message.body { return cached.text }
        let text = ConversationRowDetail.latestMessage(in: [message])
        previewTexts[conversation.id] = (message.id, message.body, text)
        return text
    }

    /// The line under a sidebar name, as the chosen detail and the conversation list on iPhone say it.
    func sidebarDetail(for conversation: BotConversation, showing detail: ConversationRowDetail) -> String {
        let conversation = current(conversation)
        let agent = conversation.kind == .direct ? participants(for: conversation).first : nil
        return detail.line(for: conversation, agent: agent, messages: messages(for: conversation),
                           latestMessage: preview(for: conversation))
    }

    func revealWorkspace(for agent: AgentRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([repository.directory(for: agent)])
    }

    func startAgents() {
        guard storageReady, !agentsStarted else { return }
        agentsStarted = true
        runtime.seedHeartbeatActivity(for: agents, conversations: conversations) { id in
            self.messagesByConversation[id]?.map(\.createdAt).max()
        }
        runtime.startAll(agents: agents, repository: repository)
        runtime.refreshCapabilities()
        // A call that rang when Noodle quit rings on, or is left as missed.
        for agent in agents where runsHere(agent.id) { ringCall(of: agent.id) }
    }

    /// `startingAgents` false leaves the bots for the app to start once it knows why it opened: opened by the link to
    /// export bots, they stay held.
    func startMonitoring(startingAgents: Bool = true) {
        guard transcriptRefreshTask == nil else { return }
        noodletAnnotations.listen()
        do { ownerAway = try repository.loadOwnerAway() }
        catch { errorMessage = error.localizedDescription }
        if ownerAway?.isActive() == false { setOwnerAway(nil) }
        if startingAgents { startAgents() }
        checkGroupArchives()
        transcriptRefreshTask = Task { @MainActor [weak self] in
            var nextDraftCheck = ContinuousClock.now
            var nextToolCheck = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                guard let self else { break }
                await self.refreshTranscriptsInBackground()
                self.noteTime()
                if ContinuousClock.now >= nextDraftCheck, self.storageReady,
                   let all = try? self.repository.loadConversations() {
                    nextDraftCheck = .now + .seconds(86400)
                    try? self.drafts.prune(present: Set(all.map(\.id)).union(self.hubMirrors.flatMap(\.localConversationIDs)))
                }
                self.checkGroupArchives()
                await self.processSharedInbox()
                guard !Task.isCancelled else { break }
                // Until the bots are started, nothing restarts or wakes one.
                if self.agentsStarted {
                    if ContinuousClock.now >= nextToolCheck {
                        nextToolCheck = .now + .seconds(5)
                        await self.reconcileToolRequests()
                    }
                    self.runtime.reconcile(agents: self.agents, repository: self.repository)
                    self.runtime.checkHeartbeats()
                }
                self.noteAgentLocations()
                self.budgets.checkExpired()
                if let saved = try? self.repository.loadOwnerAway() {
                    if self.ownerAway != saved { self.ownerAway = saved }
                    if !saved.isActive() { self.setOwnerAway(nil, sync: false) }
                } else if self.ownerAway != nil {
                    self.ownerAway = nil
                }
                self.applySuspensions()
                self.runtime.checkWakes(repository: self.repository)
                self.runtime.checkTaskReviews(repository: self.repository)
                self.runtime.checkSessionCleanup(repository: self.repository)
                if !self.ringingCalls.isEmpty { self.dropCallsOfGoneBots() }
                if self.connectsServices {
                    self.botWidgets.publish(self.widgetBots)
                    if self.storageReady { self.spotlight.publish(self.spotlightEntries) }
                }
            }
        }
        harnessUpdateTask = harnessSetup.keepUpdated(runtime)
        wakeObserver = runtime.reconcileOnWake(agents: { [weak self] in self?.agents ?? [] }, repository: repository)
        hubWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.hubs.networkChanged()
                self?.checkGroupArchives()
            }
        }
        hubs.setForeground(NSApplication.shared.isActive)
        hubActivityObservers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak hubs] _ in
                Task { @MainActor in hubs?.setForeground(NSApplication.shared.isActive) }
            }
        }
        hubCheckInTask = Task { [hubs] in await hubs.stayConnected() }
        refreshHubMirrors()
        if connectsServices { giveFaces() }
    }

    func stopMonitoring() {
        flushDrafts()
        transcriptRefreshTask?.cancel()
        transcriptRefreshTask = nil
        harnessUpdateTask?.cancel()
        harnessUpdateTask = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let hubWakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(hubWakeObserver) }
        hubWakeObserver = nil
        for observer in hubActivityObservers { NotificationCenter.default.removeObserver(observer) }
        hubActivityObservers.removeAll()
        hubs.setForeground(false)
        wakeObserver = nil
        hubCheckInTask?.cancel()
        hubCheckInTask = nil
        hubMirrorTasks.values.forEach { $0.cancel() }
        hubMirrorTasks.removeAll()
        connectionsController.stopWatching()
        runtime.stopAll()
    }
}

/// A group with a Notifications level of its own, as Settings lists it, with where it is kept: This Mac or its Hub.
struct GroupNotificationsChoice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let place: String
    let level: LinkNotifications
}

/// A button the error alert adds for one message, such as the steps that fix it.
struct ErrorLink: Equatable {
    let message: String
    let title: String
    let url: URL
}

extension NoodleStore {
    func attachmentDragProvider(_ attachment: ConversationAttachment) -> NSItemProvider {
        if hubKeeping(attachment) != nil {
            // Promised, and downloaded from the Hub when dropped.
            return AttachmentDrag.promisedProvider(for: attachment) { [weak self] in
                guard let url = await self?.downloadedFile(attachment) else { throw WorkspaceError.invalidAttachment }
                return url
            }
        }
        return AttachmentDrag.dragProvider(for: attachment, fileURL: attachmentFileURL(attachment)) { errorMessage = $0 }
    }

    /// A drop on a conversation in the sidebar. A file dragged out of another conversation is sent there at
    /// once, as Forward… sends it with no comment; anything else opens the conversation with it staged.
    func drop(_ providers: [NSItemProvider], onConversation conversationID: UUID) -> Bool {
        guard !providers.isEmpty, let conversation = conversations.first(where: { $0.id == conversationID }),
              composerUnavailableReason(for: conversation) == nil else { return false }
        Task {
            await AttachmentDrag.drop(providers, on: conversationID, forward: { attachment in
                guard await self.downloadedFile(attachment) != nil else { return }
                try self.forward(attachment, to: conversationID, comment: "")
            }, stage: { others in
                self.selectedConversationID = conversationID
                self.importAttachments(from: others, into: conversationID)
            }, failed: { self.errorMessage = $0 })
        }
        return true
    }

    func saveAttachment(_ attachment: ConversationAttachment) {
        withDownloadedFile(attachment) { [weak self] in self?.saveAttachment(attachment, from: $0) }
    }

    private func saveAttachment(_ attachment: ConversationAttachment, from fileURL: URL) {
        AttachmentDrag.presentSavePanel(for: attachment, fileURL: fileURL) { [weak self] in self?.errorMessage = $0 }
    }

    func saveTable(_ table: MessageTable) {
        MessageTableActions.save(table) { [weak self] in self?.errorMessage = $0 }
    }
}
