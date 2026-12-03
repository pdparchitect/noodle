import Foundation
import NoodleCore

/// Bundled reference material, selected by stable identifier and resolved from the current catalogue.
/// Categories and tags describe content, never a separate workflow or permission model.
public struct PionLibrary: Sendable {
    public struct Item: Codable, Hashable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let summary: String
        public let category: String
        public let tags: [String]

        public init(id: String, title: String, summary: String, category: String, tags: [String]) {
            self.id = id; self.title = title; self.summary = summary
            self.category = category; self.tags = tags
        }

        public func matches(search: String, category: String, selectedIDs: Set<String> = [], selectedOnly: Bool = false) -> Bool {
            (!selectedOnly || selectedIDs.contains(id))
                && (category.isEmpty || self.category == category) && (search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || ([title, summary, self.category] + tags).joined(separator: " ")
                    .localizedStandardContains(search.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }

    /// The selected item and its last resolved path, so the ordinary folder picker can exclude
    /// managed grants even after the app moves. Metadata is refreshed from the catalogue by identifier.
    public struct Attachment: Codable, Hashable, Sendable {
        public let item: Item
        public let path: String

        public var folder: AgentFolder {
            AgentFolder(path: path, writable: false,
                        description: "Library: \(item.title). \(item.summary) Start with GUIDE.md; use for this investigation within its objective and granted permissions.",
                        kind: .library)
        }
    }

    public let root: URL
    public let items: [Item]

    public static func bundled() throws -> Self {
        guard let root = Bundle.module.url(forResource: "Library", withExtension: nil) else {
            throw CaseError("Pion’s Library is missing from the app. Install Pion again.")
        }
        return try Self(root: root)
    }

    public init(root: URL) throws {
        self.root = root
        let identifiers = try JSONDecoder().decode([String].self, from: Data(contentsOf: root.appendingPathComponent("catalogue.json")))
        let items = try identifiers.map { try Self.read(id: $0, root: root) }
        guard Set(items.map(\.id)).count == items.count else { throw CaseError("The Library catalogue repeats an item.") }
        self.items = items
    }

    public var categories: [String] { Set(items.map(\.category)).sorted() }

    public func attach(_ selected: [Item]) throws -> [Attachment] {
        var attached: [Attachment] = []
        for item in selected {
            if attached.contains(where: { $0.item.id == item.id }) { continue }
            guard let current = items.first(where: { $0.id == item.id }) else {
                throw CaseError("Library item “\(item.title)” is unavailable.")
            }
            let attachment = Attachment(item: current, path: Self.directory(id: item.id, root: root).path)
            guard (attachment.folder.description?.count ?? 0) <= AgentFolder.descriptionLimit else {
                throw CaseError("The description of Library item “\(item.title)” is too long.")
            }
            attached.append(attachment)
        }
        return attached
    }

    /// Uses the existing shared-folder grants; Library items never gain a write grant through this picker.
    public static func folders(working: [AgentFolder], attachments: [Attachment]) throws -> [AgentFolder] {
        for attachment in attachments {
            let libraryPath = URL(fileURLWithPath: attachment.path).resolvingSymlinksInPath().path.lowercased()
            for folder in working where folder.writable {
                let workingPath = URL(fileURLWithPath: folder.path).resolvingSymlinksInPath().path.lowercased()
                guard libraryPath != workingPath && !libraryPath.hasPrefix(workingPath + "/")
                        && !workingPath.hasPrefix(libraryPath + "/") else {
                    throw CaseError("“\(attachment.item.title)” is read only. Choose a separate working folder.")
                }
            }
        }
        return working + attachments.map(\.folder)
    }

    public static func workingFolders(_ folders: [AgentFolder], attachments: [Attachment]) -> [AgentFolder] {
        let managed = Set(attachments.map(\.path))
        return folders.filter { !managed.contains($0.path) }
    }

    private static func directory(id: String, root: URL) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }

    private static func read(id: String, root: URL) throws -> Item {
        // Identifiers are path components within the bundled Library.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_.")
        guard !id.isEmpty, id != ".", id != "..", id.unicodeScalars.allSatisfy(allowed.contains) else {
            throw CaseError("Invalid Library item identifier.")
        }
        let folder = directory(id: id, root: root)
        let resolvedRoot = root.resolvingSymlinksInPath().path
        guard folder.resolvingSymlinksInPath().path.hasPrefix(resolvedRoot + "/") else {
            throw CaseError("The Library item is outside its Library folder.")
        }
        do {
            let item = try JSONDecoder().decode(Item.self, from: Data(contentsOf: folder.appendingPathComponent("item.json")))
            guard item.id == id, !item.title.isEmpty, !item.summary.isEmpty, !item.category.isEmpty else {
                throw CaseError("Invalid Library item details.")
            }
            let guide = folder.appendingPathComponent("GUIDE.md")
            guard guide.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/"),
                  !(try String(contentsOf: guide, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CaseError("The Library item needs a guide.")
            }
            return item
        } catch {
            throw CaseError("Library item “\(id)” is unavailable: \(error.localizedDescription)")
        }
    }
}
