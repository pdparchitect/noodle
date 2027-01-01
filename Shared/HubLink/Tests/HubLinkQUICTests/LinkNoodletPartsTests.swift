// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import HubWire
import XCTest

final class LinkNoodletPartsTests: XCTestCase {
    private actor Hub {
        let id = UUID()
        var grant = UUID()
        var digest = "index"
        var owner: UUID?
        func changeOwner() { owner = UUID() }
        func restart(_ next: String) { grant = UUID(); digest = next }
        func answer(_ request: LinkRequest) throws -> LinkResponse {
            switch request {
            case .noodlet:
                var item = LinkNoodlet(grant: grant, noodletID: id, revision: "r", byteCount: 12, manifest: Data(), indexDigest: digest)
                item.shareOwnerID = owner
                return .noodlet(item)
            case .noodletIndex(let page):
                guard page.grant == grant else { throw LinkError(LinkProtocol.noodletForgotten) }
                return .chunk(data: Data([1]), total: 1)
            case .noodletParts(let batch):
                guard batch.grant == grant else { throw LinkError(LinkProtocol.noodletForgotten) }
                return .noodletSlices(batch.parts.map { .init(id: $0.id, offset: $0.offset, data: Data([2])) })
            default: throw LinkError(LinkProtocol.unknownRequest)
            }
        }
    }

    func testRenewalRequiresSameIndex() async throws {
        let hub = Hub()
        let session = try await LinkNoodletSession.open(.card(conversationID: UUID(), attachmentID: UUID())) { try await hub.answer($0) }
        await hub.restart("index")
        let page = try await session.index(from: 0)
        XCTAssertEqual(page.data, Data([1]))
        let parts = [LinkNoodletPart(id: "abc", offset: 27)]
        await hub.restart("index")
        let slices = try await session.parts(parts)
        XCTAssertEqual(slices, [.init(id: "abc", offset: 27, data: Data([2]))])
        await hub.restart("changed")
        do { _ = try await session.parts(parts); XCTFail("Read from a different index") }
        catch { XCTAssertEqual((error as? LinkError)?.message, LinkProtocol.noodletForgotten) }
    }

    func testRenewalCannotChangeWhoseCopyIsRunning() async throws {
        let hub = Hub()
        await hub.changeOwner()
        let session = try await LinkNoodletSession.open(.card(conversationID: UUID(), attachmentID: UUID())) { try await hub.answer($0) }
        let original = await session.noodlet
        await hub.changeOwner()
        do {
            _ = try await session.renew(after: LinkError(LinkProtocol.noodletForgotten))
            XCTFail("Replaced the owner of a running copy")
        } catch {
            let retained = await session.noodlet
            XCTAssertEqual(retained, original)
        }
    }

    func testOldOpeningAndNewBatch() throws {
        let old = LinkNoodlet(grant: UUID(), noodletID: UUID(), revision: "r", byteCount: 0, manifest: Data())
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("indexDigest"))
        XCTAssertNil(try JSONDecoder().decode(LinkNoodlet.self, from: data).indexDigest)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("indexPending"))
        var pending = try JSONDecoder().decode(LinkNoodlet.self, from: data)
        XCTAssertNil(pending.indexPending)
        XCTAssertNil(pending.shareOwnerID)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("shareOwnerID"))
        pending.shareOwnerID = UUID()
        pending.indexPending = true
        XCTAssertEqual(try JSONDecoder().decode(LinkNoodlet.self, from: JSONEncoder().encode(pending)), pending)
        let ask = LinkRequest.noodletParts(.init(grant: old.grant, parts: [.init(id: "abc", offset: 524288)]))
        XCTAssertEqual(try LinkProtocol.decode(LinkProtocol.encode(ask)).get(), ask)
    }
}
