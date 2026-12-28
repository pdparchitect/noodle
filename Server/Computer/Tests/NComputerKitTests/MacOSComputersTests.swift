// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import XCTest
@testable import NComputerKit

/// macOS as ncomputerd's clients see it, the way they see Windows: offered where this machine can run it, made for
/// whoever asks, set up in the background, and used through Noodle's agent in it, with zsh for bots and the account's
/// home as macOS has it. A stand-in host takes QEMU's place, and a stand-in guest the agent's.
@MainActor final class MacOSComputersTests: XCTestCase {
    private var data: URL!
    private let peer = "uid:\(getuid())"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: data)
    }

    private func macOS() -> StandInAgentHost { StandInAgentHost(home: "/Users/agent") }

    private func create(_ computers: LinuxComputers, name: String = "Studio") async throws -> RemoteComputer {
        var request = ComputerRequest(.create)
        request.computer = ComputerDraft(template: "macos", name: name, description: "Xcode", symbol: "desktopcomputer", colour: 2)
        let made = try await computers.handle(request, peer: peer).computers?.first
        return try XCTUnwrap(made)
    }

    private func installed(_ computers: LinuxComputers, _ host: StandInAgentHost) async throws -> RemoteComputer {
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        return made
    }

    func testMacOSIsOfferedBesideWindowsWhereItCanRunAndOtherwiseItSaysWhy() async throws {
        let both = try LinuxComputers(data: data, windows: StandInAgentHost(), macOS: macOS())
        let templates = try await both.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ["windows", "macos"])
        XCTAssertEqual(templates?.last?.name, "macOS")

        let unable = macOS()
        unable.problem = "macOS runs only on an Apple silicon Mac running Linux."
        let windowsOnly = try LinuxComputers(data: data, windows: StandInAgentHost(), macOS: unable)
        let offered = try await windowsOnly.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(offered?.map(\.id), ["windows"])
        let none = try LinuxComputers(data: data, macOS: unable)
        do {
            _ = try await none.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered macOS where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "macOS runs only on an Apple silicon Mac running Linux.") }
    }

    func testAMacInstallsInTheBackgroundAndThenBotsUseZshInItsHome() async throws {
        let host = macOS()
        let computers = try LinuxComputers(data: data, macOS: host)
        let made = try await create(computers)
        XCTAssertTrue(made.state.hasPrefix("Installing"), made.state)
        XCTAssertEqual(made.kind, "macOS")
        XCTAssertEqual(try computers.library.load().first?.kind, .macOS)

        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        do {
            _ = try await computers.handle(start, peer: peer)
            XCTFail("Started while installing")
        } catch { XCTAssertEqual(error.localizedDescription, "macOS is still installing. Try again when it finishes.") }
        try await waitUntil { host.isInstalling }
        host.progress?("Setting up macOS")
        let doing = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(doing, "Setting up macOS")

        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told, [ComputerIdleNotice(computerID: made.id, agentID: nil,
                                                 note: "Studio finished installing macOS and is running. You can use it now.", assigned: true)])

        // A bot's terminal is the account's login zsh, through the agent.
        var open = start
        open.operation = .terminalOpen
        _ = try await computers.handle(open, peer: peer)
        try await waitUntil { host.commands.contains("exec /bin/zsh -l") }
        XCTAssertFalse(host.commands.contains(WindowsDisk.extendSystemDrive), "Windows' own steps are not run on a Mac")
        XCTAssertFalse(host.commands.contains(where: { $0.contains("powershell") }), "\(host.commands)")

        // Files go to paths as macOS writes them, and ~ is the account's home.
        var upload = start
        upload.operation = .fileUpload
        upload.transferID = UUID()
        upload.path = "~/report.txt"
        try Data("for macOS".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        let landed = try await computers.handle(upload, peer: peer)
        XCTAssertEqual(landed.path, "/Users/agent/report.txt")
        XCTAssertEqual(host.files["/Users/agent/report.txt"], Data("for macOS".utf8))
        var download = upload
        download.operation = .fileDownload
        download.transferID = UUID()
        download.path = "/Users/agent/report.txt"
        let staged = try ComputerTransferFiles.staging(root: computers.transfers, id: download.transferID!, create: true)
        _ = try await computers.handle(download, peer: peer)
        XCTAssertEqual(try Data(contentsOf: staged), Data("for macOS".utf8))
        upload.transferID = UUID()
        upload.path = "C:\\Users\\agent\\x.txt"
        try Data("x".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        do {
            _ = try await computers.handle(upload, peer: peer)
            XCTFail("Took a Windows path on a Mac")
        } catch { XCTAssertEqual(error.localizedDescription, "Use an absolute path on the computer, such as /home/me/file.txt.") }

        // Stopping shuts macOS down; starting starts it again.
        var stop = start
        stop.operation = .stop
        let stopped = try await computers.handle(stop, peer: peer).computers?.first?.state
        XCTAssertEqual(stopped, "Stopped")
        XCTAssertEqual(host.stopped, 1)
        _ = try await computers.handle(start, peer: peer)
        XCTAssertEqual(host.started, 1)
    }

    /// A stopped Mac's processors and memory change, but its disk keeps its size: macOS would not take the space.
    func testAMacsProcessorsAndMemoryChangeButNotItsDisk() async throws {
        let host = macOS()
        let computers = try LinuxComputers(data: data, macOS: host)
        let made = try await installed(computers, host)
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)
        var change = ComputerRequest(.update, computerID: made.id)
        change.computer = ComputerDraft(name: "Studio", cpus: 2, memoryGiB: 5)
        _ = try await computers.handle(change, peer: peer)
        XCTAssertEqual(try computers.library.load().first?.memoryGiB, 5)
        let size = try XCTUnwrap(try computers.library.load().first?.diskGiB)
        change.computer = ComputerDraft(name: "Studio", diskGiB: size + 32)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Grew a Mac's disk")
        } catch { XCTAssertEqual(error.localizedDescription, "This computer’s disk capacity cannot change.") }
        XCTAssertEqual(host.grown, [])
    }

    /// An installation that fails says why, in macOS's words, and its maker deletes it.
    func testAFailedInstallationSaysWhyAndItsMakerDeletesIt() async throws {
        let host = macOS()
        let computers = try LinuxComputers(data: data, macOS: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.fail("Setup Assistant stopped at Terms and Conditions.")
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Needs attention" }
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle?.first?.note
        XCTAssertEqual(told, "Studio could not install macOS: Setup Assistant stopped at Terms and Conditions. Ask whoever made it to delete it and make another.")
        _ = try await computers.handle(ComputerRequest(.delete, computerID: made.id), peer: peer)
        XCTAssertEqual(try computers.library.load().count, 0)
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }
}
