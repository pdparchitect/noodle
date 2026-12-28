// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Glibc
import XCTest
@testable import ComputerBridge

/// On Linux the kernel says which account opened a computer connection, and that decides who may use it.
final class PeerCredentialTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A provider that answers with the name it was given for its caller.
    private func provider(admitting users: Set<uid_t>, permissions: mode_t = 0o600) throws -> (URL, ComputerConnectionServer) {
        let url = folder.appendingPathComponent("c.sock")
        let server = try ComputerConnectionServer(socket: url, permissions: permissions,
                                                  authenticate: { try ComputerConnection.authenticatePeer($0, users: users) }) { _, caller in
            .init(computers: [.init(id: UUID(), name: caller, kind: "Shell", state: "Running", symbol: "terminal")])
        }
        return (url, server)
    }

    func testListedAccountIsAnsweredAndNamedByItsID() async throws {
        let (url, server) = try provider(admitting: [getuid()])
        let response = try await ComputerConnection.call(.init(.list), socket: url) {
            try ComputerConnection.authenticatePeer($0, users: [getuid()])
        }
        XCTAssertEqual(response.computers?.first?.name, "uid:\(getuid())")
        withExtendedLifetime(server) {}
    }

    func testProviderTurnsAwayAnAccountItDoesNotList() async throws {
        let (url, server) = try provider(admitting: [getuid() + 1])
        do {
            _ = try await ComputerConnection.call(.init(.list), socket: url) {
                try ComputerConnection.authenticatePeer($0, users: [getuid()])
            }
            XCTFail("An unlisted account was answered")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This account may not use the computer provider.")
        }
        withExtendedLifetime(server) {}
    }

    /// A client sends nothing to a socket run by an account it does not expect, so a stand-in learns no request.
    func testClientRefusesAProviderRunByAnotherAccount() async throws {
        let (url, server) = try provider(admitting: [getuid()])
        do {
            _ = try await ComputerConnection.call(.init(.list), socket: url) {
                try ComputerConnection.authenticatePeer($0, users: [getuid() + 1])
            }
            XCTFail("A provider run by another account was trusted")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This account may not use the computer provider.")
        }
        withExtendedLifetime(server) {}
    }

    /// A system provider lets its group in, such as a Hub running as an account of its own.
    func testProviderSetsTheSocketsPermissions() throws {
        let (url, server) = try provider(admitting: [getuid()], permissions: 0o660)
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o660)
        withExtendedLifetime(server) {}
    }
}
#endif
