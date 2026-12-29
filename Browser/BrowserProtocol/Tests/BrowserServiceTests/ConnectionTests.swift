// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import BrowserBridge
import Glibc
import XCTest

/// A server's browser provider answers only the accounts it is told to, as the kernel names them.
final class ConnectionTests: XCTestCase {
    private func socket() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent("b-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("b.sock")
    }

    func testAnAllowedAccountIsAnsweredAndNamed() async throws {
        let url = try socket()
        let me = getuid()
        let server = try BrowserConnectionServer(socket: url, authenticate: { try BrowserConnection.authenticatePeer($0, users: [me]) },
                                                handler: { request, caller in
            var response = BrowserResponse()
            response.text = "\(request.operation.rawValue) from \(caller)"
            return response
        })
        defer { withExtendedLifetime(server) {} }
        let response = try await BrowserConnection.call(BrowserRequest(.list), socket: url) {
            try BrowserConnection.authenticatePeer($0, users: [me])
        }
        XCTAssertEqual(response.text, "list from uid:\(me)")
    }

    func testAnotherAccountIsRefusedAndRefusesAProviderItDoesNotKnow() async throws {
        let url = try socket()
        let me = getuid()
        let server = try BrowserConnectionServer(socket: url, authenticate: { try BrowserConnection.authenticatePeer($0, users: [me + 1]) },
                                                handler: { _, _ in BrowserResponse() })
        defer { withExtendedLifetime(server) {} }
        let refused = try await BrowserConnection.call(BrowserRequest(.list), socket: url) {
            try BrowserConnection.authenticatePeer($0, users: [me])
        }
        XCTAssertEqual(refused.error, "This account may not use the browser provider.")
        do {
            _ = try await BrowserConnection.call(BrowserRequest(.list), socket: url) {
                try BrowserConnection.authenticatePeer($0, users: [me + 1])
            }
            XCTFail("A provider answering as another account is not asked")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This account may not use the browser provider.")
        }
    }
}
#endif
