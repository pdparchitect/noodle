// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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

    /// A person browsing an SSH computer's files, on either host: folders first, then names as Finder sorts them;
    /// a folder made, a file renamed, copied only at the version it was listed at, and removed, never recursively.
    func testAnSSHComputersFilesAreListedAndChanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("b-folder"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appendingPathComponent("a.txt"))
        try Data("x".utf8).write(to: root.appendingPathComponent("file10"))
        try Data("x".utf8).write(to: root.appendingPathComponent("file9"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        server = try await EchoSSHServer.start(files: root)
        let connection = try await SSHConnection.connect(to: SSHDestination(host: "127.0.0.1", port: server.port, user: "me"), secret: nil)
        defer { connection.close() }
        let sftp = try await SFTPClient.open(on: connection)
        defer { sftp.close() }

        let listed = try await SFTPFiles.list("/", over: sftp)
        XCTAssertEqual(listed.map(\.name), ["b-folder", "a.txt", "file9", "file10"])
        let file = try XCTUnwrap(listed.first { $0.name == "a.txt" })
        XCTAssertEqual(file.kind, "file"); XCTAssertEqual(file.size, 5); XCTAssertGreaterThan(file.modified, 0)
        XCTAssertEqual(listed.first?.kind, "directory")

        try await SFTPFiles.change("mkdir", path: "/new", over: sftp)
        try await SFTPFiles.change("rename", path: "/file9", destination: "/new/nine", over: sftp)
        try await SFTPFiles.change("copy", path: "/a.txt", destination: "/new/a copy.txt", version: file.version, over: sftp)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("new/a copy.txt"), encoding: .utf8), "hello")
        do {
            try await SFTPFiles.change("copy", path: "/a.txt", destination: "/again.txt", version: "0:0", over: sftp)
            XCTFail("Copied a file that changed since it was listed")
        } catch { XCTAssertEqual(error.localizedDescription, "The file changed; refresh and try again.") }
        do {
            try await SFTPFiles.change("remove", path: "/new", over: sftp)
            XCTFail("Removed a folder with files in it")
        } catch {}
        try await SFTPFiles.change("remove", path: "/a.txt", over: sftp)
        let inNew = try await SFTPFiles.list("/new", over: sftp), atRoot = try await SFTPFiles.list("/", over: sftp)
        XCTAssertEqual(inNew.map(\.name), ["a copy.txt", "nine"])
        XCTAssertEqual(atRoot.map(\.name), ["b-folder", "new", "file10"])
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }
}
