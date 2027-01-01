// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import HubWire
import Observation
import SurfaceWire

/// Whether this opening needs a public Internet choice on the receiving device.
public enum NoodletInternetProvenance: Equatable, Sendable {
    case unrestricted
    case received(hub: Data, person: UUID)
    case unresolved
}

/// The person's own noodlets on a Hub, as this device last heard of them, kept for when the Hub is out of reach.
@MainActor @Observable public final class HubLibrary {
    /// True while the Hub cannot list its noodlets. Nil before the first reply or on older Hubs.
    public private(set) var unavailable: Bool?
    /// Clear the visible list but keep pending edits while the Hub has turned noodlets off.
    public private(set) var disabled: Bool?
    public private(set) var noodlets: [LinkKeptNoodlet]
    /// What each noodlet's manifest says, read once.
    @ObservationIgnored public var onShareRevoked: ((UUID) -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var about: [UUID: NoodletAbout] = [:]
    @ObservationIgnored private let pairing: HubPairing
    private var url: URL { pairing.directory.appendingPathComponent("noodlets.json") }

    public init(pairing: HubPairing) {
        self.pairing = pairing
        noodlets = (try? JSONDecoder().decode([LinkKeptNoodlet].self,
                                              from: Data(contentsOf: pairing.directory.appendingPathComponent("noodlets.json")))) ?? []
        about = Self.about(noodlets)
        keep(noodlets)
    }

    /// Only the paired Hub can identify a received copy. A cached opening uses its last listing.
    public func internetProvenance(for id: UUID, source: LinkSource, grant: LinkNoodlet? = nil) -> NoodletInternetProvenance {
        if let grant, grant.noodletID != id { return .unresolved }
        if case .own(let item) = source, item != .noodlet(id) { return .unresolved }
        let listed = noodlets.first { $0.id == id }
        if let owner = grant?.shareOwnerID ?? listed?.share?.ownerID {
            guard let hub = pairing.hub?.key.x963, let person = pairing.status?.userID else { return .unresolved }
            if let share = listed?.share, share.ownerID != owner || share.isOwner != (owner == person) {
                return .unresolved
            }
            return owner == person ? .unrestricted : .received(hub: hub, person: person)
        }
        if listed != nil { return .unrestricted }
        // Older Hubs only issued direct copies through Library, never through a bot card.
        guard grant != nil else { return .unresolved }
        if case .card = source { return .unrestricted }
        if let status = pairing.status, status.acceptsNoodlets == nil { return .unrestricted }
        return .unresolved
    }

    /// Asks the Hub for them again. A Hub from before it listed them has none.
    public func refresh() async throws {
        guard pairing.status?.hasLibrary == true else { return }
        generation &+= 1
        let current = generation
        guard case .noodlets(let listed, let unavailable, let disabled) = try await pairing.request(.noodlets) else { throw LinkError("The Hub sent an unexpected answer.") }
        guard current == generation else { return }
        self.unavailable = unavailable
        if unavailable != true {
            self.disabled = disabled
            keep(listed)
        } else if pairing.status?.acceptsNoodlets != nil && disabled == false {
            self.disabled = disabled
            // The companion's missing list must neither erase local entries nor preserve revoked copies.
            keep(noodlets.filter { $0.share == nil } + listed.filter { $0.share != nil })
        }
    }

    /// End access immediately when the device leaves this account.
    public func forgetShares() {
        generation &+= 1
        keep(noodlets.filter { $0.share == nil })
    }

    public func setPinnedAt(_ date: Date?, of id: UUID) {
        var updated = noodlets
        for index in updated.indices where updated[index].id == id { updated[index].pinnedAt = date }
        keep(updated)
    }

    public private(set) var streamedIDs: Set<UUID> = []

    public func streamsOnly(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return streamedIDs.contains(id)
    }

    private func keep(_ items: [LinkKeptNoodlet]) {
        // Even a stale listing with preview revisions must not restore a Pion picture.
        var listed = items
        var live = Set<UUID>()
        for index in listed.indices where listed[index].streamOnly == true {
            let id = listed[index].id
            live.insert(id)
            listed[index].pictureRevision = nil
            listed[index].clipRevision = nil
        }
        if live != streamedIDs {
            let purge = live.subtracting(streamedIDs)
            streamedIDs = live
            if !purge.isEmpty { Self.removePreviews(purge, in: folder) }
        }
        guard listed != noodlets else { return }
        let stillShared = Set(listed.compactMap { $0.share == nil ? nil : $0.id })
        let revoked = noodlets.filter { $0.share != nil && !stillShared.contains($0.id) }
        about = Self.about(listed)
        noodlets = listed
        for item in revoked { onShareRevoked?(item.id) }
        try? JSONEncoder().encode(listed).write(to: url, options: .atomic)
    }

    private static func removePreviews(_ ids: Set<UUID>, in folder: URL) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
            guard let id = UUID(uuidString: String(name.prefix(36))), ids.contains(id) else { continue }
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    public func discardCardPreviews(_ ids: Set<UUID>, conversationID: UUID) {
        guard let hub = pairing.hub?.key, let user = pairing.status?.userID else { return }
        let scope = "\(pairing.directory.path)|\(hub.spaceKey)|\(user)|\(conversationID)"
        let directory = NoodletPreview.folder.appendingPathComponent(NoodletPreview.cacheKey(scope), isDirectory: true)
        Self.removePreviews(ids, in: directory)
    }

    /// A noodlet's preview picture, fetched once for as long as it stays the same; nil without one.
    public func picture(of id: UUID) async -> Data? {
        guard let file = await pictureFile(of: id) else { return nil }
        return try? Data(contentsOf: file)
    }

    /// WinUI reads the cached preview directly from its file.
    public func pictureFile(of id: UUID, allowDownload: Bool = true) async -> URL? {
        guard let noodlet = noodlets.first(where: { $0.id == id }), let revision = noodlet.pictureRevision else { return nil }
        let pairing = pairing
        return try? await NoodletPreview.file(id, revision: revision, kind: "png", in: folder) { _ in
            guard allowDownload, case .picture(let data?) = try await pairing.request(.picture(.noodlet(id))), !self.streamsOnly(id) else { return nil }
            return (data, true)
        }
    }

    /// A copy of a noodlet's preview video, fetched once for as long as it stays the same; nil without one.
    /// With downloads off, only a cached copy of the current revision is eligible.
    public func clip(of id: UUID, allowDownload: Bool = true) async throws -> URL? {
        guard let noodlet = noodlets.first(where: { $0.id == id }), let revision = noodlet.clipRevision else { return nil }
        let pairing = pairing
        return try await NoodletPreview.file(id, revision: revision, kind: "mp4", in: folder) { offset in
            guard allowDownload, !Task.isCancelled else { return nil }
            guard case .chunk(let data, let total) = try await pairing.request(.noodletClip(id: id, offset: offset)), !self.streamsOnly(id) else { return nil }
            return (data, offset + data.count >= total)
        }
    }

    public func cardClip(conversationID: UUID, attachmentID: UUID, revision: String) async throws -> URL? {
        guard let hub = pairing.hub?.key, let user = pairing.status?.userID else { return nil }
        let scope = "\(pairing.directory.path)|\(hub.spaceKey)|\(user)|\(conversationID)"
        let directory = NoodletPreview.folder.appendingPathComponent(NoodletPreview.cacheKey(scope), isDirectory: true)
        let copy = try await NoodletPreview.cardFile(attachmentID, revision: revision, in: directory) { [pairing] offset in
            guard pairing.hub?.key == hub, pairing.status?.userID == user,
                  case .chunk(let data, let total) = try await pairing.request(.linkCardClip(
                    conversationID: conversationID, attachmentID: attachmentID, previewRevision: revision, offset: offset)),
                  pairing.hub?.key == hub, pairing.status?.userID == user else { return nil }
            return (data, total)
        }
        guard pairing.hub?.key == hub, pairing.status?.userID == user, !Task.isCancelled else { return nil }
        return copy
    }

    private var folder: URL { NoodletPreview.folder.appendingPathComponent(pairing.directory.lastPathComponent, isDirectory: true) }

    /// What this Hub keeps for the person, for the Library: `bots` names a bot of the Hub's as this device knows it.
    public struct NoodletListings: Sendable {
        fileprivate let noodlets: [LinkKeptNoodlet]
        fileprivate let about: [UUID: NoodletAbout]

        public func listings(on key: String, bots: (UUID) -> UUID?) -> [LibraryListing] {
            noodlets.map { noodlet in
                let about = about[noodlet.id]
                // Older Hubs sent the complete manifest without a separate controller flag.
                let hasControls = noodlet.hasControls ?? (about?.controls != nil)
                return LibraryListing(id: noodlet.id, kind: .noodlet, title: about?.title ?? "Noodlet",
                                      detail: noodlet.share.map { "Shared by \($0.ownerName)" }, category: about?.category,
                                      isGame: about.map { Gamepad.legacyIsGame(category: $0.category, hasControls: $0.controls != nil) } ?? false,
                                      hasControls: hasControls, isPrivate: about?.isPrivate == true, hub: key,
                                      bots: Set([noodlet.botID.flatMap(bots)].compactMap { $0 }), openedAt: noodlet.openedAt)
            }
        }
    }

    /// The already decoded values, so a background reader can build its list away from the UI.
    public var noodletListings: NoodletListings? {
        guard pairing.hub != nil, pairing.status?.offersNoodlets != false else { return nil }
        return NoodletListings(noodlets: noodlets, about: about)
    }

    public func listings(computers: [LinkComputer], browsers: [LinkBrowser], bots: (UUID) -> UUID?) -> [LibraryListing] {
        guard let hub = pairing.hub else { return [] }
        let key = hub.key.spaceKey, status = pairing.status
        var items: [LibraryListing] = []
        if let noodletListings { items += noodletListings.listings(on: key, bots: bots) }
        items += Self.computers(computers, on: pairing, bots: bots)
        // Opened with no card only by a Hub that knows how.
        if status?.offersBrowsers != false, status?.hasLibrary == true {
            items += browsers.map {
                LibraryListing(id: $0.id, kind: .browser, title: $0.name, detail: hub.name, hub: key, bots: Set($0.botIDs.compactMap(bots)))
            }
        }
        return items
    }

    /// For devices that can open a Hub's computers without keeping the rest of the Library.
    public static func computers(_ computers: [LinkComputer], on pairing: HubPairing, bots: (UUID) -> UUID?) -> [LibraryListing] {
        guard let hub = pairing.hub, pairing.status?.offersComputers != false else { return [] }
        let key = hub.key.spaceKey
        return computers.map {
            LibraryListing(id: $0.id, kind: .computer, title: $0.name, detail: hub.name, hub: key, bots: Set($0.botIDs.compactMap(bots)))
        }
    }

    /// What the Library says of a noodlet, from its manifest.
    fileprivate struct NoodletAbout: Decodable, Sendable {
        struct Controls: Decodable, Sendable {}
        var title: String
        var category: String?
        var controls: Controls?
        var isPrivate: Bool?

        enum CodingKeys: String, CodingKey { case title, category, controls, isPrivate = "private" }
    }

    private static func about(_ noodlets: [LinkKeptNoodlet]) -> [UUID: NoodletAbout] {
        Dictionary(noodlets.compactMap { noodlet in
            (try? JSONDecoder().decode(NoodletAbout.self, from: noodlet.manifest)).map { (noodlet.id, $0) }
        }) { first, _ in first }
    }
}

/// Copies of noodlets' preview pictures and videos, wherever each noodlet is kept.
public enum NoodletPreview {
    public static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Noodlet Previews", isDirectory: true)

    fileprivate static func cacheKey(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func cardFile(_ id: UUID, revision: String, in folder: URL = folder,
                                read: @MainActor @Sendable (Int) async throws -> (Data, Int)?) async throws -> URL? {
        guard !revision.isEmpty, revision.utf8.count <= 160 else { return nil }
        let revision = cacheKey(revision)
        try Task.checkCancellation()
        let copy = folder.appendingPathComponent("\(id)-\(revision).mp4")
        if let size = try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            guard let (last, total) = try await read(size - 1), last.count == 1, total == size,
                  !Task.isCancelled else { return nil }
            return copy
        }
        var expected: Int?
        return try await file(id, revision: revision, kind: "mp4", in: folder) { offset in
            try Task.checkCancellation()
            guard let (data, total) = try await read(offset), total > offset, total <= 128 * 1_048_576,
                  data.count <= total - offset, expected == nil || expected == total else { return nil }
            expected = total
            return (data, offset + data.count == total)
        }
    }

    /// The existing preview only. A widget can use this without starting a download.
    public static func cachedFile(_ id: UUID, revision: String, kind: String, in folder: URL) -> URL? {
        let url = location(id, revision: revision, kind: kind, in: folder)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func location(_ id: UUID, revision: String, kind: String, in folder: URL) -> URL {
        folder.appendingPathComponent("\(id)-\(revision).\(kind)")
    }

    /// The copy of one in `folder`, read a piece at a time from each offset until done, unless it is there already. Nil when
    /// `read` has none.
    public static func file(_ id: UUID, revision: String, kind: String, in folder: URL = folder,
                            read: (_ offset: Int) async throws -> (data: Data, done: Bool)?) async throws -> URL? {
        let files = FileManager.default, copy = location(id, revision: revision, kind: kind, in: folder)
        if files.fileExists(atPath: copy.path) { return copy }
        var data = Data(), done = false
        while !done {
            guard let piece = try await read(data.count), !piece.data.isEmpty else { return nil }
            try Task.checkCancellation()
            data += piece.data
            done = piece.done
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in try files.contentsOfDirectory(atPath: folder.path) where old.hasPrefix(id.uuidString) && old.hasSuffix(".\(kind)") {
            try? files.removeItem(at: folder.appendingPathComponent(old))
        }
        try data.write(to: copy, options: .atomic)
        return copy
    }
}
