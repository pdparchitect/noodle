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

    /// noodled cannot give nappletd a path to its files, so it sends the file itself with the request.
    func testAFileSentWithARequestReachesTheProviderAndOnlyItsHandler() async throws {
        let url = try socket()
        let me = getuid()
        let server = try AppletConnectionServer(socket: url, authenticate: { try AppletConnection.authenticatePeer($0, users: [me]) },
                                                handler: { _, _ in AppletResponse(error: "No file came.") },
                                                handover: { request, _, file in
            var response = AppletResponse()
            response.text = "\(request.operation.rawValue): " + String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
            return response
        })
        defer { withExtendedLifetime(server) {} }
        let sent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("the noodlet".utf8).write(to: sent)
        defer { try? FileManager.default.removeItem(at: sent) }
        let file = try FileHandle(forReadingFrom: sent)
        let response = try await AppletConnection.call(AppletRequest(.validate), socket: url, attaching: file) {
            try AppletConnection.authenticatePeer($0, users: [me])
        }
        XCTAssertEqual(response.text, "validate: the noodlet")
        let plain = try await AppletConnection.call(AppletRequest(.list), socket: url) { try AppletConnection.authenticatePeer($0, users: [me]) }
        XCTAssertEqual(plain.error, "No file came.")
    }

    func testProviderErrorAlreadySentBeforeClientWriteSurvivesClose() async throws {
        let url = try socket()
        let me = getuid()
        let server = try AppletConnectionServer(socket: url, authenticate: { try AppletConnection.authenticatePeer($0, users: [me + 1]) },
                                                handler: { _, _ in XCTFail("No request should reach the handler"); return AppletResponse() })
        defer { withExtendedLifetime(server) {} }
        let response = try await AppletConnection.call(AppletRequest(.list), socket: url) { fd in
            let identity = try AppletConnection.authenticatePeer(fd, users: [me])
            // Wait for the peer to close without consuming its queued reply. Only then let the client write.
            var descriptor = pollfd(fd: fd, events: 0, revents: 0)
            XCTAssertEqual(poll(&descriptor, 1, 5000), 1)
            XCTAssertNotEqual(descriptor.revents & Int16(POLLHUP), 0)
            return identity
        }
        XCTAssertEqual(response.error, "This account may not use the applet provider.")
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
