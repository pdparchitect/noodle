// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletFormat

/// One page's saves. The WebView supplies just the store operation, never Hub routing or credentials.
actor NoodletPlayerStore {
    private let session: LinkNoodletSession
    private var opened: LinkNoodlet?

    init(session: LinkNoodletSession) {
        self.session = session
    }

    /// Takes the JSON store request from Bridge.js and returns the JSON value for its promise.
    func handle(_ message: String) async throws -> String {
        let call = try Self.request(message)
        let current = await session.noodlet
        let item = opened ?? current
        opened = item
        guard !call.isPersonal || item.personalStore == true else {
            throw AppletError("Personal storage is unavailable.")
        }
        let store = RemoteNoodletStore(supportsPersonalStore: item.personalStore == true, send: { [session] in
            try await session.savePiece(for: item, personal: call.isPersonal, id: $0, offset: $1, total: $2, data: $3)
        }, renew: { [session] in try await session.renew(after: $0) })
        let answer = try await store.perform(call)
        return String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
    }

    private static func request(_ message: String) throws -> NoodletStoreCall {
        let invalid = AppletError("Invalid noodlet storage request.")
        let encodedLimit = (NoodletStoreCall.fileLimit + 2) / 3 * 4
        // Bound the page message before parsing, allowing room for a JSON-escaped path.
        guard message.utf8.count <= encodedLimit + 16_384,
              let body = try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
              let call = NoodletStoreCall(page: body), let path = call.path,
              body.count == (call.isWrite ? 3 : 2) else { throw invalid }
        switch call.operation {
        case "list", "personalList":
            // Prefixes include the root and directories such as storage/.
            if !path.isEmpty {
                try NoodletPath.validate(path.hasSuffix("/") ? String(path.dropLast()) : path)
            }
        case "read", "personalRead":
            try NoodletPath.validate(path)
        case "write", "personalWrite":
            try NoodletPath.validate(path)
            guard let text = call.data, text.utf8.count <= encodedLimit,
                  let data = Data(base64Encoded: text), data.count <= NoodletStoreCall.fileLimit,
                  data.base64EncodedString() == text else { throw invalid }
        default:
            throw invalid
        }
        return call
    }
}

private extension LinkNoodletSession {
    /// Check the renewed grant on the session actor before sending each piece, including retries.
    func savePiece(for item: LinkNoodlet, personal: Bool, id: UUID, offset: Int, total: Int, data: Data) async throws -> Data? {
        guard noodlet.noodletID == item.noodletID, noodlet.revision == item.revision,
              !personal || noodlet.personalStore == true else {
            throw AppletError("The noodlet changed. Reopen it to continue.")
        }
        return try await call(id: id, offset: offset, total: total, data: data)
    }
}
