import AppKit
import SwiftUI
import HubLink
import NoodleCore
import NoodleRuntimeSettings
import NoodleSettingsUI

/// Window › Tasks.
struct TasksMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Tasks") { openWindow(id: TasksView.windowID) }
            .appShortcut(.showTasks)
    }
}

extension NoodleStore {
    /// Every task of the bots that are not archived, in every space, as the Tasks window lists them. A Hub's
    /// bots are here as their copies on this Mac, with the tasks the Hub last listed.
    var taskBoardEntries: [TaskBoardEntry] {
        agents.filter { $0.archivedAt == nil }.flatMap { agent -> [TaskBoardEntry] in
            let place = hubMirror(forAgent: agent.id).map { mirror in
                TaskPlace.hub(id: mirror.pairing.directory.path, name: mirror.pairing.hub?.name ?? "Noodle Hub")
            } ?? .thisMac
            return (tasksByAgent[agent.id] ?? []).map { task in
                let conversation = conversationID(for: task, of: agent.id).flatMap { id in conversations.first { $0.id == id } }
                return TaskBoardEntry(agent: agent, task: task, conversationID: conversation?.id,
                                      conversationTitle: conversation.map(title(for:)) ?? agent.displayName, place: place)
            }
        }
    }

    /// Opens a task's conversation where it shows, bringing its window forward.
    func showConversation(for entry: TaskBoardEntry) {
        guard let id = entry.conversationID else { return }
        openNotification(conversationID: id, messageID: nil)
    }
}

/// The Tasks window, so ⌘F searches its tasks while it is in front rather than the conversations.
@MainActor enum TasksWindowTracker {
    static weak var window: NSWindow?
    static var isKey: Bool { window?.isKeyWindow == true }
}

extension Notification.Name {
    static let focusTaskSearch = Notification.Name("Noodle.focusTaskSearch")
}

/// Every bot's tasks in one window, laid out as Usage is: the counts across the top, then the tasks the
/// toolbar's choices leave, grouped, beside the one selected. The person never changes a task here; they
/// write to its bot, which moves it on.
struct TasksView: View {
    static let windowID = "tasks"
    private static let agentKey = "tasksWindowBot"

    @Environment(NoodleStore.self) private var store
    @AppStorage(TaskGrouping.key) private var grouping = TaskGrouping.conversation
    @AppStorage(TaskStateFilter.key) private var state = TaskStateFilter.allOpen
    @AppStorage(Self.agentKey) private var agentFilter = ""
    @AppStorage(TaskListWidth.key) private var listWidth = TaskListWidth.ideal
    /// The list's width while the divider is dragged, kept once the drag ends.
    @State private var draggedWidth: Double?
    @State private var dragStartWidth: Double?
    @State private var search = ""
    @State private var selection: UUID?
    @FocusState private var searchIsFocused: Bool

    private var board: TaskBoard {
        TaskBoard(grouping: grouping, state: state, agentID: UUID(uuidString: agentFilter), search: search)
    }

    var body: some View {
        let entries = store.taskBoardEntries
        let choice = board
        let sections = choice.sections(entries)
        VStack(spacing: 0) {
            summary(choice.summary(of: entries))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)
            Divider()
            // A split of its own rather than HSplitView, which moved its divider whenever the list's rows changed
            // and forgot it when the window closed.
            GeometryReader { proxy in
                let width = TaskListWidth.shown(draggedWidth ?? listWidth, in: proxy.size.width)
                HStack(spacing: 0) {
                    list(sections)
                        .frame(width: width)
                    divider(width: width, total: proxy.size.width)
                    detail(sections.flatMap(\.entries).first { $0.id == selection })
                        .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(minWidth: 840, minHeight: 560)
        .navigationSubtitle(subtitle(sections))
        .searchable(text: $search, placement: .toolbar, prompt: "Search")
        .searchFocused($searchIsFocused)
        .onReceive(NotificationCenter.default.publisher(for: .focusTaskSearch)) { _ in searchIsFocused = true }
        .toolbar { toolbar() }
        .background(TasksWindowProbe())
    }

    /// A hairline between the list and the task, dragged anywhere near it as a split view's divider is.
    private func divider(width: Double, total: Double) -> some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStartWidth ?? width
                                dragStartWidth = start
                                draggedWidth = TaskListWidth.shown(start + drag.translation.width, in: total)
                            }
                            .onEnded { _ in
                                if let draggedWidth { listWidth = draggedWidth }
                                draggedWidth = nil
                                dragStartWidth = nil
                            }
                    )
            }
            // Above the task beside it, so the half of the handle over the task still takes the drag.
            .zIndex(1)
    }

    private func subtitle(_ sections: [TaskBoard.Section]) -> String {
        let count = sections.reduce(0) { $0 + $1.entries.count }
        return count == 1 ? "1 task" : "\(count) tasks"
    }

    private func summary(_ summary: TaskBoard.Summary) -> some View {
        HStack(spacing: 0) {
            stat("Open", summary.open)
            Divider().frame(height: 36)
            stat("Waiting on Me", summary.waitingOnMe)
            Divider().frame(height: 36)
            stat("Waiting on Others", summary.waitingOnOthers)
            Divider().frame(height: 36)
            stat("Done This Week", summary.doneThisWeek)
        }
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    /// As Usage's summary draws a figure.
    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value, format: .number).font(.title2.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func list(_ sections: [TaskBoard.Section]) -> some View {
        if sections.isEmpty {
            Group {
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("No Tasks", systemImage: "checklist")
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.entries) { entry in
                            TaskBoardRow(entry: entry, stateLine: TaskState.line(for: entry.task, store: store))
                                .tag(entry.id)
                        }
                    }
                }
            }
            // Return and a double click open the conversation, as they open a file in Finder.
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let entry = ids.first.flatMap({ id in store.taskBoardEntries.first { $0.id == id } }) {
                    Button("Open Conversation") { store.showConversation(for: entry) }
                        .disabled(entry.conversationID == nil)
                    Button("Copy Title") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.task.title, forType: .string)
                    }
                }
            } primaryAction: { ids in
                if let entry = ids.first.flatMap({ id in store.taskBoardEntries.first { $0.id == id } }) {
                    store.showConversation(for: entry)
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ entry: TaskBoardEntry?) -> some View {
        if let entry {
            TaskBoardDetail(entry: entry)
                .id(entry.id)
        } else {
            ContentUnavailableView("No Task Selected", systemImage: "checklist")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private func toolbar() -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("State", selection: $state) {
                ForEach([TaskStateFilter.allOpen, .waitingOnMe]) { Text($0.name).tag($0) }
                Divider()
                ForEach([TaskStateFilter.inProgress, .waiting, .done, .dropped]) { Text($0.name).tag($0) }
                Divider()
                Text(TaskStateFilter.all.name).tag(TaskStateFilter.all)
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("State")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("Bot", selection: $agentFilter) {
                Text("All Bots").tag("")
                Divider()
                ForEach(store.agents.filter { $0.archivedAt == nil }) { agent in
                    Label {
                        Text(agent.displayName)
                    } icon: {
                        if let image = BotAvatar.menuImage(for: agent) { Image(nsImage: image) }
                    }
                    .tag(agent.id.uuidString)
                }
            }
            .pickerStyle(.menu)
            // Toolbars show only a label's icon unless told otherwise.
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .help("Bot")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            Picker("Group By", selection: $grouping) {
                ForEach(TaskGrouping.allCases) { Text("By \($0.rawValue)").tag($0) }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 6)
            .help("Group By")
        }
    }
}

/// A task in the list: its bot's picture, its title with its priority, and where it stands.
private struct TaskBoardRow: View {
    let entry: TaskBoardEntry
    let stateLine: String

    var body: some View {
        HStack(spacing: 8) {
            BotAvatar(agent: entry.agent, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    TaskPriorityMark(priority: entry.task.rank)
                    Text(entry.task.title)
                        .lineLimit(1)
                }
                Text("\(entry.agent.displayName) · \(stateLine)")
                    .font(.caption)
                    .foregroundStyle(entry.isWaitingOnMe ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(SidebarTimestamp.text(for: entry.task.updatedAt))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .help(entry.task.note ?? entry.task.title)
    }
}

/// An arrow beside a high or low priority task; nothing for normal.
private struct TaskPriorityMark: View {
    let priority: AgentTask.Priority

    var body: some View {
        switch priority {
        case .high:
            Image(systemName: "arrow.up").foregroundStyle(.orange).help("High priority")
        case .low:
            Image(systemName: "arrow.down").foregroundStyle(.secondary).help("Low priority")
        case .normal:
            EmptyView()
        }
    }
}

/// The selected task: what it is, whose, where and since when, the messages around the latest one about it, and a
/// field for writing to its bot about it.
private struct TaskBoardDetail: View {
    @Environment(NoodleStore.self) private var store
    let entry: TaskBoardEntry

    private var conversation: BotConversation? {
        entry.conversationID.flatMap { id in store.conversations.first { $0.id == id } }
    }

    var body: some View {
        let task = entry.task
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        TaskPriorityMark(priority: task.rank)
                        Text(task.title)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Label(TaskState.line(for: task, store: store), systemImage: TaskState.symbol(for: task))
                        .foregroundStyle(entry.isWaitingOnMe ? Color.accentColor : .secondary)
                }
                if let note = task.note {
                    Text(note)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                facts(task)
                messages
                Divider()
                TaskComposer(store: store, agent: entry.agent, task: task) {
                    HStack(spacing: 12) {
                        Button("Open Conversation") { store.showConversation(for: entry) }
                            .buttonStyle(.accentLink)
                            .disabled(entry.conversationID == nil)
                        priorityMenu(task)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func facts(_ task: AgentTask) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                label("Bot")
                HStack(spacing: 6) {
                    BotAvatar(agent: entry.agent, size: 18)
                    Text(entry.agent.displayName)
                }
            }
            GridRow {
                label(conversation?.kind == .group ? "Group" : "Conversation")
                HStack(spacing: 6) {
                    if let conversation {
                        ConversationAvatar(participants: store.shownParticipants(for: conversation),
                                           isGroup: conversation.kind == .group, size: 18)
                    }
                    Text(entry.conversationTitle)
                }
            }
            GridRow {
                label("Place")
                Text(entry.place.name)
            }
            GridRow {
                label("Priority")
                Text(task.rank.rawValue.capitalized)
            }
            GridRow {
                label("Created")
                Text(task.createdAt, format: .dateTime.day().month().year().hour().minute())
            }
            GridRow {
                label(task.state == .waiting ? "Waiting Since" : "Updated")
                Text(task.updatedAt, format: .dateTime.day().month().year().hour().minute())
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    @ViewBuilder
    private var messages: some View {
        let excerpt = TaskMessageExcerpt(task: entry.task, in: conversation.map { store.messages(for: $0) } ?? [])
        if !excerpt.messages.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(excerpt.pinnedID == nil ? "Recent Messages" : "Messages")
                    .font(.headline)
                ForEach(excerpt.messages) { message in
                    let isPinned = message.id == excerpt.pinnedID
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(author(of: message))
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            Text(SidebarTimestamp.text(for: message.createdAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(TaskMessageExcerpt.text(of: message))
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(isPinned ? AnyShapeStyle(Color.accentColor.opacity(0.1)) : AnyShapeStyle(HierarchicalShapeStyle.quaternary.opacity(0.4)),
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        if isPinned {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.35))
                        }
                    }
                }
            }
        }
    }

    private func author(of message: ChatMessage) -> String {
        switch message.author {
        case .user: "You"
        case .agent(let id): store.agents.first { $0.id == id }?.displayName ?? "A bot"
        case .system: ""
        }
    }

    /// Asking the bot to change the priority, in a message about the task, since only the bot changes its tasks.
    /// A Hub does not pass priorities on yet, so its bots' tasks offer none.
    @ViewBuilder
    private func priorityMenu(_ task: AgentTask) -> some View {
        if entry.place == .thisMac, entry.conversationID != nil, !task.state.isFinished {
            Menu("Ask for Priority") {
                ForEach(AgentTask.Priority.allCases.filter { $0 != task.rank }, id: \.self) { priority in
                    Button(priority.rawValue.capitalized) {
                        do {
                            try store.sendFeedback("Please make this task \(priority.rawValue) priority.", on: task, of: entry.agent.id)
                        } catch {
                            store.reportTaskError(error.localizedDescription)
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}

/// Records the Tasks window, so the app's ⌘F can tell when it is in front.
private struct TasksWindowProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { TasksWindowTracker.window = window }
        }
    }
}
