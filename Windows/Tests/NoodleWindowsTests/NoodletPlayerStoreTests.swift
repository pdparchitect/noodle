// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletFormat
import Testing
@testable import NoodleWindowsApp

struct NoodletPlayerStoreTests {
    private actor Hub {
        var item = LinkNoodlet(grant: UUID(), noodletID: UUID(), revision: "one", byteCount: 1, manifest: Data())
        var calls: [NoodletStoreCall] = []
        var pieces: [LinkNoodletCall] = []
        var bytes = Data()

        init(personal: Bool = false) {
            item.personalStore = personal
        }

        func open() async throws -> LinkNoodletSession {
            try await LinkNoodletSession.open(.card(conversationID: UUID(), attachmentID: UUID())) {
                try await self.answer($0)
            }
        }

        func restart(revision: String) {
            item.grant = UUID()
            item.revision = revision
        }

        func answer(_ request: LinkRequest) throws -> LinkResponse {
            switch request {
            case .noodlet:
                return .noodlet(item)
            case .noodletCall(let piece):
                guard piece.grant == item.grant else { throw LinkError(LinkProtocol.noodletForgotten) }
                pieces.append(piece)
                #expect(piece.offset == bytes.count)
                bytes.append(piece.data)
                guard bytes.count == piece.total else { return .done }
                defer { bytes.removeAll() }
                let call = try JSONDecoder().decode(NoodletStoreCall.self, from: bytes)
                calls.append(call)
                let answer: NoodletValue
                switch call.operation {
                case "read": answer = .text("YWJj")
                case "personalRead": answer = .null
                case "write", "personalWrite": answer = .bool(true)
                case "list", "personalList": answer = .entries([])
                default: throw LinkError(LinkProtocol.unknownRequest)
                }
                return .noodletAnswer(try JSONEncoder().encode(answer))
            default: throw LinkError(LinkProtocol.unknownRequest)
            }
        }
    }

    @Test func sharedAndPersonalOperationsReturnPageValues() async throws {
        let hub = Hub(personal: true)
        let session = try await hub.open()
        let store = NoodletPlayerStore(session: session)
        #expect(try await store.handle(#"{"operation":"read","path":"abc"}"#) == #""YWJj""#)
        #expect(try await store.handle(#"{"operation":"personalRead","path":"abc"}"#) == "null")
        #expect(try await store.handle(#"{"operation":"list","path":""}"#) == "[]")
        #expect(try await store.handle(#"{"operation":"personalList","path":"storage/"}"#) == "[]")
        #expect(try await store.handle(#"{"operation":"personalWrite","path":"abc","data":""}"#) == "true")
        let calls = await hub.calls
        #expect(calls == [
            .init(operation: "read", path: "abc"), .init(operation: "personalRead", path: "abc"),
            .init(operation: "list", path: ""), .init(operation: "personalList", path: "storage/"),
            .init(operation: "personalWrite", path: "abc", data: "")
        ])
        let pieces = await hub.pieces
        #expect(pieces.allSatisfy { $0.pageID == session.pageID })
    }

    @Test func largeWriteUsesOneCall() async throws {
        let hub = Hub()
        let store = NoodletPlayerStore(session: try await hub.open())
        let encoded = Data(repeating: 1, count: RemoteNoodletStore.pieceSize).base64EncodedString()
        let message = #"{"operation":"write","path":"save","data":"\#(encoded)"}"#
        #expect(try await store.handle(message) == "true")
        let pieces = await hub.pieces
        #expect(pieces.map(\.offset) == [0, RemoteNoodletStore.pieceSize])
        #expect(Set(pieces.map(\.id)).count == 1)
        let calls = await hub.calls
        #expect(calls == [.init(operation: "write", path: "save", data: encoded)])
    }

    @Test func rejectsUntrustedFieldsSecretsAndUnsupportedPersonalStorageBeforeSending() async throws {
        let hub = Hub()
        let store = NoodletPlayerStore(session: try await hub.open())
        for message in [
            "[]", #"{"operation":"secret","path":"x"}"#, #"{"operation":"fetch","path":"y"}"#,
            #"{"operation":"read","path":"../x"}"#, #"{"operation":"list","path":"/"}"#,
            #"{"operation":"personalWrite","path":"abc","data":"YQ=="}"#,
            #"{"operation":"read","path":"x","grant":"other"}"#,
            #"{"operation":"write","path":"x","data":"","writeID":"id"}"#,
            #"{"operation":"write","path":"x"}"#, #"{"operation":"write","path":"x","data":"!?"}"#,
            #"{"operation":"write","path":"x","data":"===="}"#
        ] {
            await #expect(throws: (any Error).self) { try await store.handle(message) }
        }
        #expect(await hub.pieces.isEmpty)
    }

    @Test func rejectsOversizedWritesEvenWhenEncodedLengthFits() async throws {
        let hub = Hub()
        let store = NoodletPlayerStore(session: try await hub.open())
        let encoded = Data(repeating: 0, count: NoodletStoreCall.fileLimit + 1).base64EncodedString()
        let message = #"{"operation":"write","path":"save","data":"\#(encoded)"}"#
        await #expect(throws: AppletError.self) { try await store.handle(message) }
        #expect(await hub.pieces.isEmpty)
    }

    @Test func renewsOnlyForSameRevision() async throws {
        let hub = Hub()
        let store = NoodletPlayerStore(session: try await hub.open())
        let read = #"{"operation":"read","path":"abc"}"#
        await hub.restart(revision: "one")
        #expect(try await store.handle(read) == #""YWJj""#)
        await hub.restart(revision: "two")
        await #expect(throws: AppletError.self) { try await store.handle(read) }
        await #expect(throws: AppletError.self) { try await store.handle(read) }
        #expect(await hub.calls.count == 1)
    }
}
