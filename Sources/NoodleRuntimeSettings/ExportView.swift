// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var search = ""
    @State private var chosenBots: Set<UUID> = []
    @State private var chosenGroups: Set<UUID> = []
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
                Spacer()
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported.bundle]) }
                    Spacer()
                    Button("Done") { dismissWindow() }.keyboardShortcut(.defaultAction)
                }
            } else if agents.isEmpty {
                Text("Nothing to export").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button("Close") { dismissWindow() }
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                let visibleGroups = groups.filter { SearchQuery.matches(search, [ConversationName.display($0.displayName), $0.publicDescription]) }
                let visibleBots = agents.filter { SearchQuery.matches(search, [$0.displayName, $0.publicDescription]) }
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                List {
                    if !visibleGroups.isEmpty {
                        Section("Groups") {
                            ForEach(visibleGroups) { group in
                                Toggle(isOn: Binding(get: { chosenGroups.contains(group.id) }, set: { choose(group, $0) })) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "person.2.fill").foregroundStyle(.secondary).frame(width: 24, height: 24)
                                        Text(ConversationName.display(group.displayName))
                                    }
                                }
                            }
                        }
                    }
                    if !visibleBots.isEmpty {
                        Section(kind.capitalized + "s") {
                            ForEach(visibleBots) { agent in
                                Toggle(isOn: Binding(get: { chosenBots.contains(agent.id) }, set: { choose(agent, $0) })) {
                                    HStack(spacing: 10) {
                                        picture(agent)
                                        Text(agent.displayName)
                                    }
                                }
                            }
                        }
                    }
                }
                .overlay {
                    if visibleGroups.isEmpty && visibleBots.isEmpty {
                        Text("No results").foregroundStyle(.secondary)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                HStack {
                    Text(selection).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { dismissWindow() }.keyboardShortcut(.cancelAction)
                    Button("Export…", action: run)
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosenBots.isEmpty)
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
        guard let folder = chooseFolder() else { return }
        let bots = agents.map(\.id).filter(chosenBots.contains), groups = groups.map(\.id).filter(chosenGroups.contains)
        do {
            let bundle = try export(bots, groups, folder)
            exported = (bundle, "Exported \(selection) to \(bundle.lastPathComponent) in \(folder.lastPathComponent).")
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private var selection: String {
        func count(_ number: Int, _ noun: String) -> String {
            number == 0 ? "" : number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
        }
        return [count(chosenBots.count, kind), count(chosenGroups.count, "group")].filter { !$0.isEmpty }.joined(separator: " and ")
    }

    var chooseFolder: @MainActor () -> URL? = {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        return panel.runModal() == .OK ? panel.url : nil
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
