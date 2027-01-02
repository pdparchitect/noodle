// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletFormat

/// Only the package named by the Library opening. Saves, secrets and permission grants
/// live outside that index, and sharing never starts a page or calls its data store.
@MainActor enum NoodletExport {
    static func files(_ item: LinkKeptNoodlet, on pairing: HubPairing) async throws -> [String: Data] {
        try await files(item) { try await pairing.request($0) }
    }

    typealias Opened = (files: [String: Data], session: LinkNoodletSession, manifest: NoodletManifest)

    static func openShared(_ item: LinkKeptNoodlet, on pairing: HubPairing) async throws -> Opened {
        try await openShared(item) { try await pairing.request($0) }
    }

    private nonisolated static let damaged = LinkError("The noodlet files were incomplete or changed. Try again.")

    private nonisolated static func manifest(_ bytes: Data) throws -> NoodletManifest {
        let value = try JSONDecoder().decode(NoodletManifest.self, from: bytes)
        guard value.isPrivate != true else { throw LinkError("Remove Private before sharing this noodlet.") }
        try value.validate()
        return value
    }

    nonisolated static func files(_ item: LinkKeptNoodlet, request: @escaping LinkNoodletSession.Request) async throws -> [String: Data] {
        guard item.share == nil, item.streamOnly != true else { throw LinkError("Only your own downloadable noodlets can be shared.") }
        return try await read(item, request: request).files
    }

    nonisolated static func openShared(_ item: LinkKeptNoodlet, request: @escaping LinkNoodletSession.Request) async throws -> Opened {
        guard item.share != nil, item.streamOnly != true else { throw LinkError("Only downloadable shared copies can open here.") }
        return try await read(item, request: request)
    }

    // A shared copy opens by its own Library ID. The original on the sender's Hub
    // is a different package and must never supply files or the running page's grant.
    private nonisolated static func read(_ item: LinkKeptNoodlet, request: @escaping LinkNoodletSession.Request) async throws -> Opened {
        _ = try manifest(item.manifest)
        let source = LinkSource.own(.noodlet(item.id))
        var revision: String?
        var delay = Duration.milliseconds(100)
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            try Task.checkCancellation()
            let session = try await LinkNoodletSession.open(source, request: request)
            let opening = await session.noodlet
            guard opening.noodletID == item.id,
                  opening.shareOwnerID == nil || opening.shareOwnerID == item.share?.ownerID,
                  revision == nil || revision == opening.revision else { throw damaged }
            revision = opening.revision
            let current = try manifest(opening.manifest)
            guard (1...LinkNoodletShare.maximumBytes).contains(opening.byteCount) else {
                throw LinkError("A shared noodlet can contain up to 48 MiB of files.")
            }
            if let digest = opening.indexDigest {
                let index = try await index(session, opening, digest: digest)
                let files = try await download(index, from: session)
                guard let bytes = files["noodlet.json"], try manifest(bytes) == current, files[current.entry] != nil else { throw damaged }
                return (files, session, current)
            }
            // Windows cannot unpack the Apple archive. Wait only for an explicitly pending
            // index, opening a fresh grant each time as the mobile player does.
            guard opening.indexPending == true else { throw LinkError("Update the Hub and Applet to download this noodlet.") }
            guard ContinuousClock.now + delay <= deadline else { throw LinkError("The Hub is preparing this noodlet. Try again shortly.") }
            try await Task.sleep(for: delay)
            delay = min(delay * 2, .seconds(1))
        }
    }

    private nonisolated static func index(_ session: LinkNoodletSession, _ opening: LinkNoodlet, digest: String) async throws -> NoodletIndex {
        var data = Data(), total: Int?
        repeat {
            try Task.checkCancellation()
            let page = try await session.index(from: data.count)
            guard page.total <= 16 << 20, page.total > data.count, total == nil || total == page.total,
                  !page.data.isEmpty, page.data.count <= min(LinkProtocol.chunkSize, page.total - data.count) else { throw damaged }
            total = page.total
            data.append(page.data)
        } while data.count != total
        let index = try NoodletIndex.verified(data, digest: digest, revision: opening.revision, byteCount: opening.byteCount)
        guard index.files.count <= 4096 else { throw LinkError("A shared noodlet can contain up to 4,096 files.") }
        guard let metadata = index.files.first(where: { $0.path == "noodlet.json" }), metadata.byteCount <= 65536,
              index.files.allSatisfy({ !$0.path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) }) else { throw damaged }
        return index
    }

    private nonisolated static func download(_ index: NoodletIndex, from session: LinkNoodletSession) async throws -> [String: Data] {
        var seen = Set<String>()
        var remaining = index.files.flatMap(\.units).filter { seen.insert($0.sha256).inserted }[...]
        var units: [String: Data] = [:], partial = Data()
        while !remaining.isEmpty {
            try Task.checkCancellation()
            var request = [LinkNoodletPart]()
            for unit in remaining.prefix(LinkNoodletPartsRequest.maximumParts) {
                request.append(.init(id: unit.sha256, offset: request.isEmpty ? partial.count : 0))
            }
            let slices = try await session.parts(request)
            guard !slices.isEmpty, slices.count <= request.count else { throw damaged }
            var budget = LinkProtocol.chunkSize
            for (i, slice) in slices.enumerated() {
                guard let unit = remaining.first, slice.id == unit.sha256, slice.offset == partial.count,
                      !slice.data.isEmpty, slice.data.count <= min(budget, unit.byteCount - partial.count) else { throw damaged }
                budget -= slice.data.count
                partial.append(slice.data)
                if partial.count < unit.byteCount {
                    guard i == slices.count - 1 else { throw damaged }
                    break
                }
                guard NoodletIndex.sha256(partial) == unit.sha256 else { throw damaged }
                units[unit.sha256] = partial
                partial = Data()
                remaining = remaining.dropFirst()
            }
        }
        var files: [String: Data] = [:]
        for file in index.files {
            try Task.checkCancellation()
            var data = Data()
            for unit in file.units {
                guard let bytes = units[unit.sha256], bytes.count == unit.byteCount else { throw damaged }
                data.append(bytes)
            }
            guard NoodletIndex.sha256(data) == file.sha256 else { throw damaged }
            files[file.path] = data
        }
        return files
    }
}
