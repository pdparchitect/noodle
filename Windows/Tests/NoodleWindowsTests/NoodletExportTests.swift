// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletFormat
import Testing
@testable import NoodleWindowsApp

struct NoodletExportTests {
    private actor Hub {
        enum Mode { case pending, privateOpening, privateFile, oversized, old, corrupt, changed, badOffset, badIndex, wrongID, wrongOwner }

        let mode: Mode
        let index: Data
        let parts: [String: Data]
        let item: LinkKeptNoodlet
        let files: [String: Data]
        var opening: LinkNoodlet
        var opens = 0, pages = 0, reads = 0

        init(_ mode: Mode) throws {
            self.mode = mode
            var manifest = NoodletManifest(title: "Piano")
            let normal = try JSONEncoder().encode(manifest)
            manifest.isPrivate = true
            let hidden = try JSONEncoder().encode(manifest)
            let id = UUID()
            item = LinkKeptNoodlet(id: id, manifest: normal)
            let html = Data("<html>Hello</html>".utf8)
            files = ["noodlet.json": mode == .privateFile ? hidden : normal, "index.html": html, "sub/copy.html": html, "empty": Data()]
            var content: [String: Data] = [:]
            let recipe = NoodletIndex(files: files.sorted { $0.key < $1.key }.map { name, bytes in
                let digest = NoodletIndex.sha256(bytes)
                content[digest] = bytes
                return .init(path: name, byteCount: bytes.count, sha256: digest)
            })
            parts = content
            index = try recipe.encoded()
            opening = LinkNoodlet(grant: UUID(), noodletID: id, revision: recipe.revision,
                                 byteCount: mode == .oversized ? LinkNoodletShare.maximumBytes + 1 : files.values.reduce(0) { $0 + $1.count },
                                 manifest: mode == .privateOpening ? hidden : normal,
                                 indexDigest: mode == .old ? nil : NoodletIndex.sha256(index))
        }

        nonisolated var shared: LinkKeptNoodlet {
            var copy = item
            copy.share = .init(ownerID: UUID(), ownerName: "Someone", sourceID: UUID(), isOwner: false)
            return copy
        }

        func answer(_ request: LinkRequest) throws -> LinkResponse {
            switch request {
            case .ownNoodlet(let id) where id == item.id:
                opens += 1
                if mode == .wrongOwner { opening.shareOwnerID = UUID() }
                if mode == .wrongID { opening.noodletID = UUID() }
                if mode == .pending && opens == 1 {
                    var building = opening
                    building.indexDigest = nil
                    building.indexPending = true
                    return .noodlet(building)
                }
                return .noodlet(opening)
            case .noodletIndex(let page) where page.grant == opening.grant:
                pages += 1
                let end = min(page.offset + 197, index.count)
                return .chunk(data: index.subdata(in: page.offset..<end), total: mode == .badIndex ? Int.max : index.count)
            case .noodletParts(let batch) where batch.grant == opening.grant:
                reads += 1
                if mode == .changed {
                    opening.revision = "new"
                    throw LinkError(LinkProtocol.noodletForgotten)
                }
                guard let part = batch.parts.first, let bytes = parts[part.id], part.offset < bytes.count else {
                    throw AppletError("Unexpected part request.")
                }
                let end = min(part.offset + 11, bytes.count)
                var piece = bytes.subdata(in: part.offset..<end)
                if mode == .corrupt { piece[0] ^= 1 }
                return .noodletSlices([.init(id: part.id, offset: mode == .badOffset ? 1 : part.offset, data: piece)])
            default:
                Issue.record("Only the source opening, index and indexed package files may be requested.")
                throw AppletError("Unexpected Hub request.")
            }
        }
    }

    @Test func onlyVerifiedPackageFilesLeaveTheSource() async throws {
        let hub = try Hub(.pending)
        let files = try await NoodletExport.files(hub.item) { try await hub.answer($0) }
        #expect(files == hub.files)
        #expect(await hub.opens == 2)
        #expect(await hub.pages > 1)
        #expect(await hub.reads > 2)
    }

    @Test func opensCopyWithItsOwnSessionAndCurrentManifest() async throws {
        let hub = try Hub(.pending)
        var copy = hub.shared
        copy.manifest = try JSONEncoder().encode(NoodletManifest(title: "Earlier title"))
        let result = try await NoodletExport.openShared(copy) { try await hub.answer($0) }
        #expect(result.files == hub.files)
        #expect(result.manifest == NoodletManifest(title: "Piano"))
        let opened = await result.session.noodlet
        #expect(opened == (await hub.opening))
        #expect(opened.noodletID == copy.id)
        #expect(await hub.opens == 2)
    }

    @Test func sharedPlayerRejectsOriginalsAndLiveStreamsBeforeOpening() async throws {
        let hub = try Hub(.pending)
        var live = hub.shared
        live.streamOnly = true
        for item in [hub.item, live] {
            await #expect(throws: LinkError.self) { try await NoodletExport.openShared(item) { try await hub.answer($0) } }
        }
        #expect(await hub.opens == 0)
    }

    @Test func privateLiveAndAlreadySharedItemsNeverOpen() async throws {
        let hub = try Hub(.pending)
        var hidden = hub.item, live = hub.item
        var manifest = NoodletManifest(title: "Private")
        manifest.isPrivate = true
        hidden.manifest = try JSONEncoder().encode(manifest)
        live.streamOnly = true
        for item in [hidden, live, hub.shared] {
            await #expect(throws: LinkError.self) { try await NoodletExport.files(item) { try await hub.answer($0) } }
        }
        #expect(await hub.opens == 0)
    }

    @Test func refusesChangedDamagedOrUnavailableFiles() async throws {
        for mode in [Hub.Mode.privateOpening, .privateFile, .oversized, .old, .corrupt, .changed, .badOffset, .badIndex, .wrongID, .wrongOwner] {
            for shared in [false, true] {
                let hub = try Hub(mode)
                if shared {
                    await #expect(throws: LinkError.self) { try await NoodletExport.openShared(hub.shared) { try await hub.answer($0) } }
                } else {
                    await #expect(throws: LinkError.self) { try await NoodletExport.files(hub.item) { try await hub.answer($0) } }
                }
                if [.privateOpening, .oversized, .old, .wrongID, .wrongOwner].contains(mode) { #expect(await hub.pages == 0) }
                if mode == .badIndex { #expect(await hub.reads == 0) }
            }
        }
    }
}
