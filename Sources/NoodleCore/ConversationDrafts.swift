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
    private var enqueue: ((Saved, URL, Bool) -> Void)?

    @MainActor public init(repository: WorkspaceRepository, writer: Writer) {
        self.init(repository: repository)
        enqueue = { writer.save($0, to: $1, immediately: $2) }
    }

    public mutating func forget(_ ids: Set<UUID>) {
        for id in ids {
            drafts[id] = nil
            if let folder {
                let file = folder.appendingPathComponent("\(id).json")
                if let enqueue { enqueue(Saved(draft: Draft()), file, true) }
                else { try? Saved(draft: Draft()).write(to: file) }
            }
        }
    }

    public mutating func prune(present: Set<UUID>, now: Date = Date()) throws {
        guard let folder else { return }
        for id in try Self.prune(in: folder, present: present, now: now) { drafts[id] = nil }
    }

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
            let immediately = newValue.isEmpty || self[conversationID].attachments != newValue.attachments
            drafts[conversationID] = newValue.isEmpty ? nil : newValue
            if let folder {
                let file = folder.appendingPathComponent("\(conversationID).json")
                if let enqueue { enqueue(Saved(draft: newValue), file, immediately); return }
                do { try Saved(draft: newValue).write(to: file) }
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

extension ConversationDrafts {
    /// Each file has at most one pending snapshot. A clear or a send supersedes
    /// queued typing, even if the timer is already waiting on the main queue.
    @MainActor public final class Writer {
        private var pending: [URL: Saved] = [:]
        private var timer: Task<Void, Never>?
        public var failed: (() -> Void)?

        public init() {}

        public func save(_ value: Saved, to file: URL, immediately: Bool) {
            pending[file] = value
            if immediately { flush(); return }
            guard timer == nil else { return }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self?.flush()
            }
        }

        public func flush() {
            timer?.cancel()
            timer = nil
            for (file, value) in pending {
                do {
                    try value.write(to: file)
                    pending[file] = nil
                } catch { failed?() }
            }
        }

        public func discard(in directory: URL) {
            pending = pending.filter { $0.key.deletingLastPathComponent().standardizedFileURL.path != directory.standardizedFileURL.path }
        }
    }

    /// Only a complete list can establish absence. Measure from the first
    /// missing observation, never from the last time the person typed.
    @discardableResult
    public static func prune(in folder: URL, present: Set<UUID>, now: Date = Date()) throws -> Set<UUID> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let record = folder.appendingPathComponent("absent.json")
        let previous = (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: record))) ?? [:]
        var missing: [String: Date] = [:]
        var removed = Set<UUID>()
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !present.contains(id) else { continue }
            let since = previous[id.uuidString] ?? now
            if now.timeIntervalSince(since) >= 90 * 86400 {
                try fm.removeItem(at: file)
                removed.insert(id)
            } else { missing[id.uuidString] = since }
        }
        if previous != missing {
            if missing.isEmpty { try fm.removeItem(at: record) }
            else { try AtomicFile.write(JSONEncoder().encode(missing), to: record) }
        }
        return removed
    }
}
