// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Unsent composer state lives with the conversation, not the selected view.
/// A desktop can opt into private files outside the transcript and agent inboxes.
public struct ConversationDrafts {
    public struct Draft: Codable, Equatable {
        public var text = ""
        public var attachments: [ConversationAttachment] = []

        public init() {}

        public var isEmpty: Bool { text.isEmpty && attachments.isEmpty }

        /// Whether Send has something to send, in every app: words or a file; spaces and new lines alone are not a message.
        public var canSend: Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        }
    }

    /// Windows queues file URLs until send. Mac attachments already have a repository record.
    public struct Saved: Codable {
        public var draft: Draft
        public var files: [URL]

        public init(draft: Draft, files: [URL] = []) {
            self.draft = draft
            self.files = files
        }

        public static func load(from file: URL, attachmentExists: (ConversationAttachment) -> Bool = { _ in false })
            throws -> (saved: Saved, missing: Bool) {
            var saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            let count = saved.files.count + saved.draft.attachments.count
            saved.files.removeAll { !$0.isFileURL || (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) != true }
            saved.draft.attachments.removeAll { !attachmentExists($0) }
            return (saved, count != saved.files.count + saved.draft.attachments.count)
        }

        public func write(to file: URL) throws {
            if draft.isEmpty && files.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFile.write(JSONEncoder().encode(self), to: file)
        }
    }

    public static let missingFileNote = "A queued file is no longer available and was left out of the draft."
    private var folder: URL?
    public private(set) var notice: String?
    private var drafts: [UUID: Draft] = [:]

    public init() {}

    public init(repository: WorkspaceRepository) {
        let directory = repository.rootURL.appendingPathComponent("Drafts", isDirectory: true)
        folder = directory
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            do {
                let (saved, missing) = try Saved.load(from: file) { item in
                    item.conversationID == id && FileManager.default.fileExists(atPath: repository.attachmentFileURL(item).path)
                }
                if !saved.draft.isEmpty { drafts[id] = saved.draft }
                if missing {
                    notice = Self.missingFileNote
                    try saved.write(to: file)
                }
            } catch { notice = "A conversation draft could not be restored." }
        }
    }

    public subscript(conversationID: UUID) -> Draft {
        get { drafts[conversationID] ?? Draft() }
        set {
            guard self[conversationID] != newValue else { return }
            drafts[conversationID] = newValue.isEmpty ? nil : newValue
            if let folder {
                do { try Saved(draft: newValue).write(to: folder.appendingPathComponent("\(conversationID).json")) }
                catch { notice = "A conversation draft could not be saved." }
            }
        }
    }

    public var hasContent: Bool { !drafts.isEmpty }

    public mutating func clear(_ conversationID: UUID) {
        self[conversationID] = Draft()
    }

    public mutating func retainConversations(_ ids: Set<UUID>) {
        drafts = drafts.filter { ids.contains($0.key) }
    }
}
