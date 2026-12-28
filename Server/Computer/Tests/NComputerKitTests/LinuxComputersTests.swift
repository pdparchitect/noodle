// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import ComputerServiceTesting
import Foundation
import XCTest
@testable import NComputerKit

/// ncomputerd as its clients see it, against an SSH server in this process: the administrator adds a computer, and
/// bots, through a Hub, start it and use its terminals, each only their own.
@MainActor final class LinuxComputersTests: XCTestCase {
    private var server: EchoSSHServer!
    private var data: URL!
    private let peer = "uid:1000"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? await server?.channel.close()
        try? FileManager.default.removeItem(at: data)
    }

    private func added(password: String? = nil) async throws -> (LinuxComputers, Computer) {
        server = try await EchoSSHServer.start(password: password)
        let computers = try LinuxComputers(data: data)
        let computer = try await computers.addSSH(name: "Windows", address: "me@127.0.0.1:\(server.port)",
                                                  secret: password.map { .password($0) })
        return (computers, computer)
    }

    private func request(_ operation: ComputerOperation, _ computer: Computer? = nil, agent: UUID? = nil) -> ComputerRequest {
        var request = ComputerRequest(operation)
        request.computerID = computer?.id
        request.agentID = agent
        return request
    }

    func testTheAdministratorAddsAComputerWithItsSignInAndItsKeyTrusted() async throws {
        let (computers, computer) = try await added(password: "open sesame")
        XCTAssertEqual(computer.ssh?.hostKey, server.hostKeyLine)
        XCTAssertEqual(computer.ssh?.credential, .password)
        XCTAssertEqual(try computers.library.load().map(\.name), ["Windows"])
        XCTAssertEqual(try SSHSecretStore.files(in: data.appendingPathComponent("Secrets")).load(computer.id), .password("open sesame"))

        // A sign-in the server refuses, or a name already taken, leaves nothing behind.
        do {
            _ = try await computers.addSSH(name: "Other", address: "me@127.0.0.1:\(server.port)", secret: .password("wrong"))
            XCTFail("Added with a refused sign-in")
        } catch { XCTAssertEqual(error.localizedDescription, "The server did not accept the password for me.") }
        do {
            _ = try await computers.addSSH(name: "windows", address: "me@127.0.0.1:\(server.port)", secret: .password("open sesame"))
            XCTFail("Added a second computer with the same name")
        } catch { XCTAssertEqual(error.localizedDescription, "There is already a computer named windows.") }
        XCTAssertEqual(try computers.library.load().count, 1)

        try await computers.remove(named: "Windows")
        XCTAssertEqual(try computers.library.load().count, 0)
        XCTAssertNil(try SSHSecretStore.files(in: data.appendingPathComponent("Secrets")).load(computer.id))
    }

    func testClientsAreToldWhatThisProviderDoesAndMakes() async throws {
        let (computers, _) = try await added()
        var handshake = request(.list)
        handshake.capabilitiesOnly = true
        let capabilities = try await computers.handle(handshake, peer: peer).capabilities
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(capabilities))
        XCTAssertNoThrow(try ComputerCapabilities.requireManagement(capabilities))
        XCTAssertNoThrow(try ComputerCapabilities.requireTerminalList(capabilities))
        XCTAssertNoThrow(try ComputerCapabilities.requireFileTransfer(capabilities))
        XCTAssertTrue(capabilities?.features.contains(SurfaceSocket.feature) ?? false, "And live views, of Desktops")
        let templates = try await computers.handle(request(.templates), peer: peer).templates
        XCTAssertEqual(templates, [])
    }

    func testABotStartsTheComputerAndUsesOnlyItsOwnTerminals() async throws {
        let (computers, computer) = try await added()
        let bot = UUID(), other = UUID()
        let listed = try await computers.handle(request(.list), peer: peer).computers
        XCTAssertEqual(listed?.map(\.name), ["Windows"])
        XCTAssertEqual(listed?.first?.state, "Stopped")

        _ = try await computers.handle(request(.start, computer, agent: bot), peer: peer)
        let running = try await computers.handle(request(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(running, "Running")

        let opened = try await computers.handle(request(.terminalOpen, computer, agent: bot), peer: peer)
        let terminal = try XCTUnwrap(opened.terminalID)
        var write = request(.terminalWrite, computer, agent: bot)
        write.terminalID = terminal
        write.data = Data("dir\r\n".utf8)
        _ = try await computers.handle(write, peer: peer)
        var read = request(.terminalRead, computer, agent: bot)
        read.terminalID = terminal
        read.offset = 0
        try await waitUntil {
            let reply = try await computers.handle(read, peer: self.peer)
            return String(decoding: reply.data ?? Data(), as: UTF8.self).contains("dir")
        }

        // Another bot neither reads it nor lists it.
        var theirs = read
        theirs.agentID = other
        do {
            _ = try await computers.handle(theirs, peer: peer)
            XCTFail("Another bot read the terminal")
        } catch { XCTAssertEqual(error.localizedDescription, "Terminal session is unavailable or belongs to another agent.") }
        let mine = try await computers.handle(request(.terminalList, computer, agent: bot), peer: peer).terminals?.map(\.id)
        XCTAssertEqual(mine, [terminal])
        let others = try await computers.handle(request(.terminalList, computer, agent: other), peer: peer).terminals
        XCTAssertEqual(others, [])

        // A card shows the bot's terminal as it is now.
        var preview = request(.preview, computer, agent: bot)
        preview.terminalID = terminal
        let shown = try await computers.handle(preview, peer: peer)
        XCTAssertEqual(shown.view, "terminal")
        XCTAssertTrue(String(decoding: shown.data ?? Data(), as: UTF8.self).contains("dir"))

        // Losing the computer ends the bot's terminals.
        _ = try await computers.handle(request(.revoke, computer, agent: bot), peer: peer)
        do {
            _ = try await computers.handle(read, peer: peer)
            XCTFail("A revoked terminal was read")
        } catch {}
    }

    func testStoppingEndsTheComputersTerminals() async throws {
        let (computers, computer) = try await added()
        let bot = UUID()
        _ = try await computers.handle(request(.start, computer, agent: bot), peer: peer)
        let opened = try await computers.handle(request(.terminalOpen, computer, agent: bot), peer: peer)
        let terminal = try XCTUnwrap(opened.terminalID)
        let stopped = try await computers.handle(request(.stop, computer, agent: bot), peer: peer)
        XCTAssertEqual(stopped.computers?.first?.state, "Stopped")
        var read = request(.terminalRead, computer, agent: bot)
        read.terminalID = terminal
        do {
            _ = try await computers.handle(read, peer: peer)
            XCTFail("Read a terminal on a stopped computer")
        } catch { XCTAssertTrue(error.localizedDescription.hasPrefix("Computer is stopped."), error.localizedDescription) }
    }

    func testAHubSaysWhomAComputerIsForAndRenamesIt() async throws {
        let (computers, computer) = try await added()
        var owner = request(.setOwner, computer)
        owner.owner = ComputerOwner(id: UUID(), name: "Ada")
        _ = try await computers.handle(owner, peer: peer)
        let listedOwner = try await computers.handle(request(.list), peer: peer).computers?.first?.owner
        XCTAssertEqual(listedOwner, owner.owner)
        XCTAssertEqual(try computers.library.load().first?.hubOwner?.name, "Ada", "Kept across restarts")

        var update = request(.update, computer)
        update.computer = ComputerDraft(template: "", name: "Build box", description: "Visual Studio", symbol: "pc", colour: 2)
        let renamed = try await computers.handle(update, peer: peer).computers?.first
        XCTAssertEqual(renamed?.name, "Build box")
        XCTAssertEqual(renamed?.description, "Visual Studio")
        XCTAssertEqual(renamed?.symbol, "pc")
    }

    func testWhatItCannotDoYetItSaysSo() async throws {
        let (computers, computer) = try await added()
        do {
            _ = try await computers.handle(request(.create), peer: peer)
            XCTFail("Made a computer")
        } catch { XCTAssertEqual(error.localizedDescription, "This Noodle Computer does not make that kind of computer.") }
        do {
            _ = try await computers.handle(request(.delete, computer), peer: peer)
            XCTFail("Deleted a computer")
        } catch { XCTAssertEqual(error.localizedDescription, "Remove this computer on its server with ncomputerctl.") }
    }

    /// A bot's file goes to the computer and comes back, through the folder the client stages it in, as noodled does.
    func testABotMovesFilesToAndFromTheComputer() async throws {
        let files = data.appendingPathComponent("guest-files")
        let transfers = data.appendingPathComponent("transfers")
        for folder in [files, transfers] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        server = try await EchoSSHServer.start(files: files)
        let computers = try LinuxComputers(data: data, transfers: transfers)
        let computer = try await computers.addSSH(name: "Build box", address: "me@127.0.0.1:\(server.port)", secret: nil)
        let bot = UUID()
        _ = try await computers.handle(request(.start, computer, agent: bot), peer: peer)

        let content = Data((0..<200_000).map { UInt8($0 % 251) })
        var upload = request(.fileUpload, computer, agent: bot)
        upload.transferID = UUID()
        upload.path = "/report.bin"
        try content.write(to: try ComputerTransferFiles.staging(root: transfers, id: upload.transferID!, create: true))
        let sent = try await computers.handle(upload, peer: peer)
        XCTAssertEqual(sent.byteCount, 200_000)
        XCTAssertEqual(try Data(contentsOf: files.appendingPathComponent("report.bin")), content)
        do {
            upload.transferID = UUID()
            try content.write(to: try ComputerTransferFiles.staging(root: transfers, id: upload.transferID!, create: true))
            _ = try await computers.handle(upload, peer: peer)
            XCTFail("Replaced a file that was there")
        } catch { XCTAssertTrue(error.localizedDescription.contains("already"), error.localizedDescription) }

        var download = request(.fileDownload, computer, agent: bot)
        download.transferID = UUID()
        download.path = "/report.bin"
        let staging = try ComputerTransferFiles.staging(root: transfers, id: download.transferID!, create: true)
        let received = try await computers.handle(download, peer: peer)
        XCTAssertEqual(received.byteCount, 200_000)
        XCTAssertEqual(try Data(contentsOf: staging), content)
    }

    /// A file that changes while it downloads is not handed over cut short, as the Mac checks too.
    func testADownloadOfAFileThatChangesSaysSo() async throws {
        let files = data.appendingPathComponent("guest-files")
        let transfers = data.appendingPathComponent("transfers")
        for folder in [files, transfers] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let log = files.appendingPathComponent("build.log")
        try Data(repeating: 65, count: 100_000).write(to: log)
        server = try await EchoSSHServer.start(files: files, onRead: {
            // The log grows while it is read, as a running build's does.
            if let handle = try? FileHandle(forWritingTo: log) { _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(repeating: 66, count: 10)); try? handle.close() }
        })
        let computers = try LinuxComputers(data: data, transfers: transfers)
        let computer = try await computers.addSSH(name: "Build box", address: "me@127.0.0.1:\(server.port)", secret: nil)
        let bot = UUID()
        _ = try await computers.handle(request(.start, computer, agent: bot), peer: peer)
        var download = request(.fileDownload, computer, agent: bot)
        download.transferID = UUID()
        download.path = "/build.log"
        _ = try ComputerTransferFiles.staging(root: transfers, id: download.transferID!, create: true)
        do {
            _ = try await computers.handle(download, peer: peer)
            XCTFail("Handed over a file that changed")
        } catch { XCTAssertEqual(error.localizedDescription, "The file changed while it downloaded. Try again.") }
    }

    /// Bots name Windows paths as Windows does; Windows' SSH names them /C:/ over SFTP.
    func testWindowsPathsReachSFTPInWindowsForm() throws {
        XCTAssertEqual(try GuestPaths.sftp("C:\\Users\\agent\\a.txt", windows: true), "/C:/Users/agent/a.txt")
        XCTAssertEqual(try GuestPaths.sftp("c:/Users/agent/a.txt", windows: true), "/C:/Users/agent/a.txt")
        XCTAssertEqual(try GuestPaths.sftp("/C/Users/agent/a.txt", windows: true), "/C:/Users/agent/a.txt")
        XCTAssertThrowsError(try GuestPaths.sftp("Users\\agent\\a.txt", windows: true))
        XCTAssertEqual(try GuestPaths.sftp("/home/me/a.txt", windows: false), "/home/me/a.txt")
        XCTAssertThrowsError(try GuestPaths.sftp("a.txt", windows: false))
        XCTAssertThrowsError(try GuestPaths.sftp("/home/../etc/passwd", windows: false))
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }

    /// The administrator names a computer however they type it, or by its ID, as Noodle Computer's other tools do; a
    /// name two computers share is refused rather than taken for either.
    func testTheAdministratorNamesAComputerHoweverTheyTypeIt() throws {
        let computers = try LinuxComputers(data: data)
        func kept(_ name: String) throws -> Computer {
            var computer = Computer(name: name, kind: .ssh)
            computer.ssh = try SSHDestination(address: "ada@example.com")
            try FileManager.default.createDirectory(at: computers.library.stagingDirectory(for: computer.id), withIntermediateDirectories: false)
            return try computers.library.commit(computer)
        }
        let james = try kept("James’s Computer"), lab = try kept("Lab"), other = try kept("lab")
        XCTAssertEqual(try computers.named("james's computer").id, james.id)
        XCTAssertEqual(try computers.named(lab.id.uuidString).id, lab.id)
        XCTAssertThrowsError(try computers.named("LAB")) {
            XCTAssertEqual($0.localizedDescription, "Several computers are named LAB; name it by its ID, from ncomputerctl list.")
        }
        XCTAssertThrowsError(try computers.named("Den")) { XCTAssertEqual($0.localizedDescription, "There is no computer named Den.") }
        _ = other
    }
}
