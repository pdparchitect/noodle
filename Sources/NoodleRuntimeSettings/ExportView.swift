import AppKit
import NoodleCore
import SwiftUI

/// Packs bots and groups to move to another machine, together in one export in a folder the person chooses. A group
/// takes every bot in it along. The app archives what it packed, so none runs in two places.
public struct ExportView: View {
    public let agents: [AgentRecord]
    /// The groups that can go: every bot in each is among `agents`.
    public let groups: [BotConversation]
    /// Packs these bots and groups into the folder and archives them; answers where the export went.
    public let export: ([UUID], [UUID], URL) throws -> URL
    /// What happens to what was packed, said under the list.
    public let afterward: String
    /// What the app calls a bot, such as "agent".
    let kind: String
    let picture: (AgentRecord) -> AnyView
    @State private var chosenBots: Set<UUID> = []
    @State private var chosenGroups: Set<UUID> = []
    @State private var folder = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    @State private var exported: (bundle: URL, said: String)?
    @State private var problem: String?

    public init(agents: [AgentRecord], groups: [BotConversation] = [], kind: String = "bot", afterward: String,
                picture: @escaping (AgentRecord) -> AnyView, export: @escaping ([UUID], [UUID], URL) throws -> URL) {
        self.agents = agents
        self.groups = groups
        self.kind = kind
        self.afterward = afterward
        self.picture = picture
        self.export = export
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let exported {
                Text(exported.said)
                Text(afterward).foregroundStyle(.secondary)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported.bundle]) }
                Spacer()
            } else if agents.isEmpty {
                Text("Nothing to export").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !groups.isEmpty {
                        Section("Groups") {
                            ForEach(groups) { group in
                                Toggle(isOn: Binding(get: { chosenGroups.contains(group.id) }, set: { choose(group, $0) })) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "person.2.fill").foregroundStyle(.secondary).frame(width: 24, height: 24)
                                        Text(ConversationName.display(group.displayName))
                                    }
                                }
                            }
                        }
                    }
                    Section(kind.capitalized + "s") {
                        ForEach(agents) { agent in
                            Toggle(isOn: Binding(get: { chosenBots.contains(agent.id) }, set: { choose(agent, $0) })) {
                                HStack(spacing: 10) {
                                    picture(agent)
                                    Text(agent.displayName)
                                }
                            }
                        }
                    }
                }
                HStack {
                    Text(folder?.path ?? "No folder").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…", action: chooseFolder)
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("Export", action: run)
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosenBots.isEmpty || folder == nil)
                }
            }
        }
        .padding(20)
    }

    /// A group takes its bots along; a bot left out takes out the groups it is in.
    private func choose(_ group: BotConversation, _ on: Bool) {
        if on {
            chosenGroups.insert(group.id)
            chosenBots.formUnion(group.participantIDs)
        } else {
            chosenGroups.remove(group.id)
        }
    }

    private func choose(_ agent: AgentRecord, _ on: Bool) {
        if on {
            chosenBots.insert(agent.id)
        } else {
            chosenBots.remove(agent.id)
            chosenGroups.subtract(groups.filter { $0.participantIDs.contains(agent.id) }.map(\.id))
        }
    }

    private func run() {
        guard let folder else { return }
        let bots = agents.map(\.id).filter(chosenBots.contains), groups = groups.map(\.id).filter(chosenGroups.contains)
        do {
            let bundle = try export(bots, groups, folder)
            let things = [count(bots.count, kind), count(groups.count, "group")].filter { !$0.isEmpty }.joined(separator: " and ")
            exported = (bundle, "Exported \(things) to \(bundle.lastPathComponent) in \(folder.lastPathComponent).")
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func count(_ number: Int, _ noun: String) -> String {
        number == 0 ? "" : number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK { folder = panel.url }
    }
}

/// Asks for an export to import, as File › Import does.
public enum ImportPanel {
    /// The export chosen, or nil when the person cancels.
    @MainActor public static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Import"
        panel.message = "Choose a .\(NoodleExport.fileExtension) export."
        return panel.runModal() == .OK ? panel.url : nil
    }
}
