// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import XCTest
@testable import NComputerKit

/// Linux computers as ncomputerd's clients see them, the way they see Windows and macOS: offered where this machine
/// can run them, each kind with its release, made for whoever asks, set up in the background, and used through Noodle's
/// agent in them, with bash for bots in the account's home. A stand-in host takes QEMU's place.
@MainActor final class UbuntuComputersTests: XCTestCase {
    private var data: URL!
    private let peer = "uid:\(getuid())"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: data)
    }

    private func linux() -> StandInAgentHost { StandInAgentHost(home: "/home/agent") }

    private func create(_ computers: LinuxComputers, name: String = "Builder") async throws -> RemoteComputer {
        var request = ComputerRequest(.create)
        request.computer = ComputerDraft(template: "ubuntu-24.04", name: name, description: "Linux builds", symbol: "terminal", colour: 3)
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

    func testRemovalGoesThroughTheHostEvenWhenTheClientHasNoOpenSession() async throws {
        let host = linux()
        let daemon = try LinuxComputers(data: data, linux: host)
        let made = try await installed(daemon, host)
        let client = try LinuxComputers(data: data)
        do { try await client.remove(named: made.name); XCTFail("Removed a machine offline") }
        catch { XCTAssertTrue(error.localizedDescription.contains("ncomputerd")) }
        XCTAssertEqual(try daemon.library.load().map(\.id), [made.id])
        host.remainsRunning = true
        do {
            _ = try await daemon.handle(ComputerRequest(.delete, computerID: made.id), peer: peer)
            XCTFail("Removed a machine while it was still stopping")
        } catch { XCTAssertTrue(error.localizedDescription.contains("stopping")) }
        XCTAssertEqual(try daemon.library.load().map(\.id), [made.id])
        host.remainsRunning = false
        _ = try await daemon.handle(ComputerRequest(.delete, computerID: made.id), peer: peer)
        XCTAssertEqual(host.stopped, 1)
        XCTAssertTrue(try daemon.library.load().isEmpty)
    }

    func testComputersAndTemplatesFromBeforeReleasesStillOpen() throws {
        let saved = try JSONEncoder().encode(Computer(name: "Builder", kind: .linux))
        XCTAssertNil(try JSONDecoder().decode(Computer.self, from: saved).release)
        let old = Data(#"{"id":"linux","name":"Linux","description":"Desktop","symbol":"terminal"}"#.utf8)
        let template = try JSONDecoder().decode(ComputerTemplateSummary.self, from: old)
        XCTAssertNil(template.release)
        XCTAssertNil(template.kind)
    }

    /// Each kind is offered with its release, so a client can show the release, and later choose between several.
    func testEachKindIsOfferedWithItsRelease() async throws {
        let computers = try LinuxComputers(data: data, windows: StandInAgentHost(), macOS: StandInAgentHost(home: "/Users/agent"), linux: linux())
        let templates = try await computers.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ["windows", "macos", "ubuntu-24.04"])
        XCTAssertEqual(templates?.map(\.name), ["Windows", "macOS", "Linux"])
        XCTAssertEqual(templates?.map(\.kind), ["Windows", "macOS", "Linux"])
        XCTAssertEqual(templates?.map(\.release), ["Windows 11", "macOS 27.3.1", "Ubuntu 24.04"])

        let unable = linux()
        unable.problem = "This machine has no KVM that Noodle Computer may use, which Linux needs."
        let none = try LinuxComputers(data: data, linux: unable)
        do {
            _ = try await none.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered Linux where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM that Noodle Computer may use, which Linux needs.") }
    }

    func testALinuxComputerInstallsInTheBackgroundAndThenBotsUseBashInItsHome() async throws {
        let host = linux()
        let computers = try LinuxComputers(data: data, linux: host)
        let made = try await create(computers)
        XCTAssertTrue(made.state.hasPrefix("Installing"), made.state)
        XCTAssertEqual(made.kind, "Linux")
        XCTAssertEqual(made.release, "Ubuntu 24.04")
        let kept = try XCTUnwrap(try computers.library.load().first)
        XCTAssertEqual(kept.kind, .linux)
        XCTAssertEqual(kept.release, "Ubuntu 24.04")

        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        do {
            _ = try await computers.handle(start, peer: peer)
            XCTFail("Started while installing")
        } catch { XCTAssertEqual(error.localizedDescription, "Ubuntu is still installing. Try again when it finishes.") }
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told, [ComputerIdleNotice(computerID: made.id, agentID: nil,
                                                 note: "Builder finished installing Ubuntu and is running. You can use it now.", assigned: true)])

        // A bot's terminal is the account's login bash, through the agent, and none of Windows' own steps run.
        var open = start
        open.operation = .terminalOpen
        _ = try await computers.handle(open, peer: peer)
        try await waitUntil { host.commands.contains("exec /bin/bash -l") }
        XCTAssertFalse(host.commands.contains(WindowsDisk.extendSystemDrive), "\(host.commands)")

        // Files go to paths as Linux writes them, and ~ is the account's home.
        var upload = start
        upload.operation = .fileUpload
        upload.transferID = UUID()
        upload.path = "~/notes.txt"
        try Data("for Linux".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        let landed = try await computers.handle(upload, peer: peer)
        XCTAssertEqual(landed.path, "/home/agent/notes.txt")
        XCTAssertEqual(host.files["/home/agent/notes.txt"], Data("for Linux".utf8))

        // Stopping shuts it down; starting starts it again.
        let stopped = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer).computers?.first?.state
        XCTAssertEqual(stopped, "Stopped")
        XCTAssertEqual(host.stopped, 1)
        _ = try await computers.handle(start, peer: peer)
        XCTAssertEqual(host.started, 1)
    }

    /// A stopped Linux computer's disk grows, which Linux takes when it next starts.
    func testALinuxComputersDiskGrows() async throws {
        let host = linux()
        let computers = try LinuxComputers(data: data, linux: host)
        let made = try await installed(computers, host)
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)
        // Keep the stand-in within the runner's resources, including VMs reporting just under 4 GiB.
        var fixture = try XCTUnwrap(try computers.library.load().first)
        fixture.cpuCount = 1
        fixture.memoryGiB = 1
        let size = try computers.library.save(fixture).diskGiB
        var change = ComputerRequest(.update, computerID: made.id)
        change.computer = ComputerDraft(name: "Builder", diskGiB: size + 32)
        _ = try await computers.handle(change, peer: peer)
        XCTAssertEqual(host.grown, [size + 32])
        XCTAssertEqual(try computers.library.load().first?.diskGiB, size + 32)
    }

    func testAFailedInstallationSaysWhyAndItsMakerDeletesIt() async throws {
        let host = linux()
        let computers = try LinuxComputers(data: data, linux: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.fail("Ubuntu's setup did not finish.")
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Needs attention" }
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle?.first?.note
        XCTAssertEqual(told, "Builder could not install Ubuntu: Ubuntu's setup did not finish. Ask whoever made it to delete it and make another.")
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
