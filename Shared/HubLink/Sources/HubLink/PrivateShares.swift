// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// Something to share with a bot privately: a secret as typed, or a file's content.
public enum ShareContent: Hashable, Sendable {
    case secret(String), file(name: String, Data)

    /// A file on this device. Its size is checked before it is read, so a huge one is refused without loading it.
    public static func file(at url: URL) throws -> ShareContent {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard values.isDirectory != true else { throw LinkError("\(url.lastPathComponent) is a folder. Share files only.") }
        guard (values.fileSize ?? 0) <= LinkShare.byteLimit else {
            throw LinkError("\(url.lastPathComponent) is larger than \(LinkShare.byteLimit / 1_048_576) MB.")
        }
        return .file(name: url.lastPathComponent, try Data(contentsOf: url))
    }
}

extension LinkShareDraft {
    /// A draft of `items`, each file first given to `upload` a piece at a time.
    @MainActor public init(_ items: [(name: String, content: ShareContent)], with bot: UUID, answering request: UUID? = nil, messageID: UUID = UUID(), note: String? = nil,
                           for expiry: LinkShare.Expiry, upload: @MainActor (LinkSharePiece) async throws -> Void) async throws {
        self.init(botID: bot, answering: request, messageID: messageID, items: [], note: note, expiry: expiry)
        for item in items {
            switch item.content {
            case .secret(let secret): self.items.append(.init(name: item.name, secret: secret))
            case .file(let filename, let data):
                let id = UUID()
                for offset in stride(from: 0, to: max(data.count, 1), by: LinkProtocol.chunkSize) {
                    try await upload(LinkSharePiece(upload: id, offset: offset, data: Data(data.dropFirst(offset).prefix(LinkProtocol.chunkSize))))
                }
                self.items.append(.init(name: item.name, upload: id, filename: filename))
            }
        }
    }
}

extension HubPairing {
    /// Shares with a bot on this Hub privately, or answers its request. The same sent again after an answer that never
    /// came keeps its message, so the Hub shares it once.
    public func share(_ items: [(name: String, content: ShareContent)], with bot: UUID, answering request: UUID? = nil,
                      note: String? = nil, for expiry: LinkShare.Expiry) async throws {
        var hasher = Hasher()
        for value in [AnyHashable(bot), AnyHashable(request), AnyHashable(note), AnyHashable(expiry)] { hasher.combine(value) }
        for item in items { hasher.combine(item.name); hasher.combine(item.content) }
        let content = hasher.finalize()
        let messageID = unansweredShare.flatMap { $0.content == content ? $0.messageID : nil } ?? UUID()
        unansweredShare = (content, messageID)
        let draft = try await LinkShareDraft(items, with: bot, answering: request, messageID: messageID, note: note, for: expiry) {
            _ = try await self.request(.uploadShareFile($0))
        }
        _ = try await self.request(.sharePrivately(draft))
        unansweredShare = nil
    }

    /// Declines a bot's request, or removes what was shared with it.
    public func endShare(_ id: UUID, of bot: UUID) async throws {
        _ = try await request(.endShare(botID: bot, shareID: id))
    }
}
