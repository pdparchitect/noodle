import ComputerBridge
import ComputerCore
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import XCTest
@testable import ComputerService
import ComputerServiceTesting

/// The SSH client both hosts use, against a server in this process on the loopback address: it signs in, and a
/// client's shell carries what is typed and keeps what it shows for reading back. The Mac's own SSH tests also
/// cover its terminal window, its Files browser and SFTP.
@MainActor final class SSHClientTests: XCTestCase {
    private var server: EchoSSHServer!

    override func tearDown() async throws {
        try? await server?.channel.close()
    }

    private func start(password: String? = nil) async throws -> SSHDestination {
        server = try await EchoSSHServer.start(password: password)
        return SSHDestination(host: "127.0.0.1", port: server.port, user: "me")
    }

    func testItSignsInWithTheRightPasswordOnly() async throws {
        let destination = try await start(password: "open sesame")
        let connection = try await SSHConnection.connect(to: destination, secret: .password("open sesame"))
        XCTAssertEqual(connection.hostKey.split(separator: " ").prefix(2), server.hostKeyLine.split(separator: " ").prefix(2))
        connection.close()
        do {
            _ = try await SSHConnection.connect(to: destination, secret: .password("wrong")).close()
            XCTFail("Signed in with the wrong password")
        } catch { XCTAssertEqual(error.localizedDescription, "The server did not accept the password for me.") }
    }

    func testAClientsShellCarriesInputAndKeepsItsOutput() async throws {
        let connection = try await SSHConnection.connect(to: try await start(), secret: nil)
        defer { connection.close() }
        let shell = try await SSHClientShell.open(on: connection)
        try await shell.write(Data("hello from the bot\n".utf8))
        try await waitUntil { String(decoding: (try await shell.read(from: 0)).data ?? Data(), as: UTF8.self).contains("hello from the bot") }
        let recent = try await shell.recent(5)
        XCTAssertEqual(recent.data?.count, 5, "Only the last bytes asked for")
        let runs = await shell.runsCommand()
        XCTAssertNil(runs, "A server cannot say whether a command runs")
        try await shell.write(Data("exit\n".utf8))
        try await waitUntil { shell.exited }
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }
}
