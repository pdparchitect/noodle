// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
@_exported import NoodleWallpaperCore

extension WorkspaceRepository {
    public func loadBackground(conversationID: UUID) throws -> ConversationBackground {
        let url = conversationDirectory(id: conversationID).appendingPathComponent("background.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return ConversationBackground() }
        return try JSONDecoder().decode(ConversationBackground.self, from: Data(contentsOf: url))
    }

    public func backgroundImageURL(_ background: ConversationBackground, conversationID: UUID) -> URL? {
        guard let name = background.imageFilename,
              name == (name as NSString).lastPathComponent,
              ["jpg", "heic", "heif", "mov", "mp4", "m4v", "metal"].contains((name as NSString).pathExtension),
              UUID(uuidString: (name as NSString).deletingPathExtension) != nil else { return nil }
        return conversationDirectory(id: conversationID).appendingPathComponent("Backgrounds", isDirectory: true)
            .appendingPathComponent(name)
    }

    /// Whether `url` is a plain file in the conversation's own folder, so nothing put there, such as
    /// a link, leads whoever reads it to a file elsewhere.
    public func isOwnBackgroundFile(_ url: URL, conversationID: UUID) -> Bool {
        let root = rootURL.standardizedFileURL.path, path = url.standardizedFileURL.path
        let folder = conversationDirectory(id: conversationID).appendingPathComponent("Backgrounds", isDirectory: true)
        guard url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path, path.hasPrefix(root + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
        // Only where the repository itself is may go through links; nothing inside it may.
        return url.resolvingSymlinksInPath().path == rootURL.resolvingSymlinksInPath().path + path.dropFirst(root.count)
    }

    /// Where the small copy a phone shows is kept, beside the background and deleted with it.
    /// A still picture or a shader is its own small copy.
    public func compactBackgroundURL(_ background: ConversationBackground, conversationID: UUID) -> URL? {
        guard let url = backgroundImageURL(background, conversationID: conversationID) else { return nil }
        switch background.mediaKind ?? .image {
        case .image, .shader: return url
        case .video: return url.deletingPathExtension().appendingPathExtension("compact.mp4")
        case .dynamicImage: return url.deletingPathExtension().appendingPathExtension("compact.jpg")
        }
    }

    @discardableResult public func setBackground(conversationID: UUID, preset: ConversationBackgroundPreset?,
                                                 commit: () throws -> Void = {}) throws -> ConversationBackground {
        try persistBackground(ConversationBackground(preset: preset), conversationID: conversationID, commit: commit)
    }

    @discardableResult public func setBackground(conversationID: UUID, imageData: Data,
                                                 commit: () throws -> Void = {}) throws -> ConversationBackground {
        let output = try Self.backgroundJPEG(imageData)
        let directory = conversationDirectory(id: conversationID)
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("conversation.json").path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let background = ConversationBackground(imageFilename: "\(UUID().uuidString.lowercased()).jpg")
        let url = backgroundImageURL(background, conversationID: conversationID)!
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AtomicFile.write(output, to: url)
        do { return try persistBackground(background, conversationID: conversationID, commit: commit) }
        catch { try? FileManager.default.removeItem(at: url); throw error }
    }

    /// A picture sent in a conversation, as the background of that conversation or of another one.
    @discardableResult public func setBackground(from attachment: ConversationAttachment,
                                                 in conversationID: UUID? = nil) throws -> ConversationBackground {
        let url = attachmentFileURL(attachment)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= 50 * 1024 * 1024 else { throw ConversationBackgroundError.invalidImage }
        return try setBackground(conversationID: conversationID ?? attachment.conversationID, imageData: Data(contentsOf: url))
    }

    /// A picture background is kept as a JPEG. Where pictures cannot be redrawn, the app makes the JPEG, as Noodle for
    /// Windows does with its own imaging, and it is kept as it comes; any other picture is refused.
    private static func backgroundJPEG(_ imageData: Data) throws -> Data {
        #if canImport(AVFoundation)
        return try BackgroundMedia.jpegData(from: imageData)
        #else
        guard imageData.count <= 50 * 1024 * 1024, Pictures.mediaType(of: imageData) == "image/jpeg" else {
            throw ConversationBackgroundError.invalidImage
        }
        return imageData
        #endif
    }

    /// Keep the previous media until the enclosing settings commit succeeds.
    /// If it throws, restore the exact previous metadata (including its absence).
    func persistBackground(_ background: ConversationBackground, conversationID: UUID,
                           commit: () throws -> Void = {}) throws -> ConversationBackground {
        let directory = conversationDirectory(id: conversationID)
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("conversation.json").path) else {
            throw WorkspaceError.missingConversation(conversationID)
        }
        let metadata = directory.appendingPathComponent("background.json")
        let previousData = FileManager.default.fileExists(atPath: metadata.path) ? try Data(contentsOf: metadata) : nil
        let previous = try previousData.map { try JSONDecoder().decode(ConversationBackground.self, from: $0) }
            ?? ConversationBackground()
        try AtomicFile.write(JSONEncoder().encode(background), to: metadata)
        do { try commit() }
        catch {
            if let previousData { try AtomicFile.write(previousData, to: metadata) }
            else { try FileManager.default.removeItem(at: metadata) }
            throw error
        }
        if let old = backgroundImageURL(previous, conversationID: conversationID), previous.imageFilename != background.imageFilename {
            try? FileManager.default.removeItem(at: old)
            if let compact = compactBackgroundURL(previous, conversationID: conversationID) { try? FileManager.default.removeItem(at: compact) }
        }
        return background
    }
}
