import AppKit
import NoodleCore
import SwiftUI

/// Packs bots to move to another machine, each into its own bundle in a folder the person chooses. The app archives
/// each bot it packed, so none runs in two places.
public struct ExportBotsView: View {
    public let agents: [AgentRecord]
    /// Packs these bots into the folder and archives them; answers where each went.
    public let export: ([UUID], URL) throws -> [URL]
    /// What happens to a bot once packed, said under the list.
    public let afterward: String
    /// What the app calls a bot, such as "agent".
    let kind: String
    let picture: (AgentRecord) -> AnyView
    @State private var chosen: Set<UUID> = []
    @State private var folder = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    @State private var exported: [URL] = []
    @State private var problem: String?

    public init(agents: [AgentRecord], kind: String = "bot", afterward: String, picture: @escaping (AgentRecord) -> AnyView,
                export: @escaping ([UUID], URL) throws -> [URL]) {
        self.agents = agents
        self.kind = kind
        self.afterward = afterward
        self.picture = picture
        self.export = export
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if agents.isEmpty, exported.isEmpty {
                Text("No \(kind)s to export").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !exported.isEmpty {
                Text(exported.count == 1 ? "Exported 1 \(kind) to \(folder?.lastPathComponent ?? "the folder")."
                                         : "Exported \(exported.count) \(kind)s to \(folder?.lastPathComponent ?? "the folder").")
                Text(afterward).foregroundStyle(.secondary)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(exported) }
                Spacer()
            } else {
                List(agents) { agent in
                    Toggle(isOn: Binding(get: { chosen.contains(agent.id) },
                                         set: { if $0 { chosen.insert(agent.id) } else { chosen.remove(agent.id) } })) {
                        HStack(spacing: 10) {
                            picture(agent)
                            Text(agent.displayName)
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
                    Button("Export") {
                        guard let folder else { return }
                        do {
                            exported = try export(agents.map(\.id).filter(chosen.contains), folder)
                            problem = nil
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || folder == nil)
                }
            }
        }
        .padding(20)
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

/// Asks for a bot bundle to import, as File › Import does.
public enum ImportBotPanel {
    /// The bundle chosen, or nil when the person cancels.
    @MainActor public static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Import"
        panel.message = "Choose a .\(BotBundle.fileExtension) bundle."
        return panel.runModal() == .OK ? panel.url : nil
    }
}
