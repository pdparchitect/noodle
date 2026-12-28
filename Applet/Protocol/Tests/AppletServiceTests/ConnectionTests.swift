// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import AppletBridge
import Glibc
import XCTest

/// A server's applet provider answers only the accounts it is told to, as the kernel names them.
final class ConnectionTests: XCTestCase {
    private func socket() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent("a-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("a.sock")
    }

    func testAnAllowedAccountIsAnsweredAndNamed() async throws {
        let url = try socket()
        let me = getuid()
        let server = try AppletConnectionServer(socket: url, authenticate: { try AppletConnection.authenticatePeer($0, users: [me]) },
                                                handler: { request, caller in
            var response = AppletResponse()
            response.text = "\(request.operation.rawValue) from \(caller)"
            return response
        })
        defer { withExtendedLifetime(server) {} }
        let response = try await AppletConnection.call(AppletRequest(.list), socket: url) {
            try AppletConnection.authenticatePeer($0, users: [me])
        }
        XCTAssertEqual(response.text, "list from uid:\(me)")
    }

    func testAnotherAccountIsRefusedAndRefusesAProviderItDoesNotKnow() async throws {
        let url = try socket()
        let me = getuid()
        let server = try AppletConnectionServer(socket: url, authenticate: { try AppletConnection.authenticatePeer($0, users: [me + 1]) },
                                                handler: { _, _ in AppletResponse() })
        defer { withExtendedLifetime(server) {} }
        let refused = try await AppletConnection.call(AppletRequest(.list), socket: url) {
            try AppletConnection.authenticatePeer($0, users: [me])
        }
        XCTAssertEqual(refused.error, "This account may not use the applet provider.")
        do {
            _ = try await AppletConnection.call(AppletRequest(.list), socket: url) {
                try AppletConnection.authenticatePeer($0, users: [me + 1])
            }
            XCTFail("A provider answering as another account is not asked")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This account may not use the applet provider.")
        }
    }
}
#endif
