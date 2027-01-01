// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import ComputerServiceTesting
import ComputerContainers
import SurfaceWire
import Foundation
import XCTest
@testable import NComputerKit

/// Windows as ncomputerd's clients see it: offered where this machine can run it, made for whoever asks, installed
/// in the background, and used through Noodle Computer's agent in it, as on the Mac. A stand-in host takes QEMU's
/// place, and a stand-in guest the agent's.
@MainActor final class WindowsComputersTests: XCTestCase {
    private var data: URL!
    // The account running the tests, which ncomputerd takes for its administrator, as it does in CI as root.
    private let peer = "uid:\(getuid())"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: data)
    }

    private func create(_ computers: LinuxComputers, name: String = " Build box ") async throws -> RemoteComputer {
        var request = ComputerRequest(.create)
        request.computer = ComputerDraft(template: "windows", name: name, description: "Visual Studio", symbol: "pc", colour: 1)
        let made = try await computers.handle(request, peer: peer).computers?.first
        return try XCTUnwrap(made)
    }

    func testWindowsIsOfferedOnlyWhereItCanRunAndOtherwiseItSaysWhy() async throws {
        let computers = try LinuxComputers(data: data, windows: StandInAgentHost())
        let templates = try await computers.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ["windows"])
        XCTAssertEqual(templates?.first?.name, "Windows")

        let unable = StandInAgentHost()
        unable.problem = "This machine has no KVM."
        let elsewhere = try LinuxComputers(data: data, windows: unable)
        do {
            _ = try await elsewhere.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered Windows where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM.") }
    }

    func testAWindowsComputerInstallsInTheBackgroundAndThenBotsUseIt() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        XCTAssertEqual(made.name, "Build box")
        XCTAssertEqual(made.description, "Visual Studio")
        XCTAssertEqual(made.hasWebDisplay, true, "Its screen is what bots share and people watch")
        XCTAssertTrue(made.state.hasPrefix("Installing"), made.state)
        XCTAssertEqual(try computers.library.load().first?.kind, .windows)

        // Bots wait for it.
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        do {
            _ = try await computers.handle(start, peer: peer)
            XCTFail("Started while installing")
        } catch { XCTAssertEqual(error.localizedDescription, "Windows is still installing. Try again when it finishes.") }
        try await waitUntil { host.isInstalling }
        host.progress?("Installing Windows")
        let doing = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(doing, "Installing Windows")

        // Installed, it is running, and a bot's terminal is PowerShell through the agent.
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        XCTAssertEqual(try computers.library.load().first?.installationComplete, true)
        XCTAssertNil(try computers.library.load().first?.ssh, "Reached through its agent, not the network")
        // Its bots are told, once, through the Hub's next look at notices.
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told, [ComputerIdleNotice(computerID: made.id, agentID: nil,
                                                 note: "Build box finished installing Windows and is running. You can use it now.", assigned: true)])
        let again = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(again, [])
        _ = try await computers.handle(start, peer: peer)
        var open = start
        open.operation = .terminalOpen
        let opened = try await computers.handle(open, peer: peer).terminalID
        let terminal = try XCTUnwrap(opened)
        var write = start
        write.operation = .terminalWrite
        write.terminalID = terminal
        write.data = Data("Get-Date\r\n".utf8)
        _ = try await computers.handle(write, peer: peer)
        var read = write
        read.operation = .terminalRead
        read.data = nil
        read.offset = 0
        try await waitUntil { String(decoding: try await computers.handle(read, peer: self.peer).data ?? Data(), as: UTF8.self).contains("Get-Date") }

        // Files go and come through the agent, at paths written as Windows writes them.
        let transfers = computers.transfers
        var upload = start
        upload.operation = .fileUpload
        upload.transferID = UUID()
        upload.path = "C:\\Users\\agent\\report.txt"
        try Data("for Windows".utf8).write(to: try ComputerTransferFiles.staging(root: transfers, id: upload.transferID!, create: true))
        let sent = try await computers.handle(upload, peer: peer).byteCount
        XCTAssertEqual(sent, 11)
        XCTAssertEqual(host.files["C:\\Users\\agent\\report.txt"], Data("for Windows".utf8))
        var download = upload
        download.operation = .fileDownload
        download.transferID = UUID()
        let staged = try ComputerTransferFiles.staging(root: transfers, id: download.transferID!, create: true)
        let received = try await computers.handle(download, peer: peer).byteCount
        XCTAssertEqual(received, 11)
        XCTAssertEqual(try Data(contentsOf: staged), Data("for Windows".utf8))

        // An agent that says a file is smaller than what it sends gets no more onto the server than it said.
        host.put("C:\\Users\\agent\\big.bin", Data(repeating: 7, count: 4096))
        host.announce("C:\\Users\\agent\\big.bin", size: 8)
        download.transferID = UUID()
        download.path = "C:\\Users\\agent\\big.bin"
        let capped = try ComputerTransferFiles.staging(root: transfers, id: download.transferID!, create: true)
        do { _ = try await computers.handle(download, peer: peer); XCTFail("The download should fail") } catch {}
        let kept = (try? FileManager.default.attributesOfItem(atPath: capped.path)[.size] as? Int) ?? 0
        XCTAssertLessThanOrEqual(kept, 8)

        // ~ is Windows' home, as its agent says.
        upload.transferID = UUID()
        upload.path = "~/key.pem"
        try Data("key".utf8).write(to: try ComputerTransferFiles.staging(root: transfers, id: upload.transferID!, create: true))
        let landed = try await computers.handle(upload, peer: peer).path
        XCTAssertEqual(landed, "/C/Users/agent/key.pem")
        XCTAssertEqual(host.files["C:\\Users\\agent\\key.pem"], Data("key".utf8))

        // Stopping shuts Windows down.
        var stop = start
        stop.operation = .stop
        let stopped = try await computers.handle(stop, peer: peer).computers?.first?.state
        XCTAssertEqual(stopped, "Stopped")
        XCTAssertEqual(host.stopped, 1)
        _ = try await computers.handle(start, peer: peer)
        XCTAssertEqual(host.started, 1)
    }

    func testLivePasteTracksLateHelloRestartAndReconnectWithoutReplaying() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host, openH264: try ciscosOpenH264())
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        var fds = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0]), viewer = SurfaceSocket(fd: fds[1])
        let opened = await computers.surface(ComputerRequest(.surfaceStream, computerID: made.id), peer: peer, socket: companion)
        XCTAssertNil(opened.error)
        var updates = [SurfacePaste]()
        let reading = Task {
            for await frame in viewer.frames {
                if let update = SurfacePaste(frame) { updates.append(update) }
            }
        }
        defer { reading.cancel(); viewer.close(); companion.close() }
        try host.connectPasteAgent()
        try await waitUntil { updates == [.available(true)] }
        guard !updates.isEmpty else { return }
        viewer.send(SurfaceControl.input(.paste("first")).encoded)
        try await waitUntil { updates.last == .accepted }
        host.disconnectAgent()
        try await waitUntil { updates.last == .available(false) }
        viewer.send(SurfaceControl.input(.paste("discard")).encoded)
        try await waitUntil { if case .failed = updates.last { return true }; return false }
        try host.connectPasteAgent()
        try await waitUntil { updates.last == .available(true) }
        viewer.send(SurfaceControl.input(.paste("second")).encoded)
        try await waitUntil { updates.last == .accepted }
        XCTAssertEqual(updates.count, 6)
        XCTAssertEqual(host.pasted, [Data("first".utf8), Data("second".utf8)])
    }

    func testLivePasteUsesOnlyTheInstalledAgentAndNeverTypesClipboardText() async throws {
        for template in ["windows", "macos", "ubuntu-24.04"] {
            let host = StandInAgentHost()
            host.supportsPaste = template == "windows"
            let computers = try LinuxComputers(data: data.appendingPathComponent(template), windows: host, macOS: host,
                                               linux: host, openH264: try ciscosOpenH264())
            var request = ComputerRequest(.create)
            request.computer = ComputerDraft(template: template, name: "Box", description: "", symbol: "pc", colour: 1)
            let result = try await computers.handle(request, peer: peer)
            let id = try XCTUnwrap(result.computers?.first?.id)
            try await waitUntil { host.isInstalling }
            host.finish()
            try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
            var fds = [Int32](repeating: -1, count: 2)
            XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
            let companion = SurfaceSocket(fd: fds[0]), viewer = SurfaceSocket(fd: fds[1])
            defer { viewer.close(); companion.close() }
            let opened = await computers.surface(ComputerRequest(.surfaceStream, computerID: id), peer: peer, socket: companion)
            XCTAssertNil(opened.error)
            var frames = viewer.frames.makeAsyncIterator()
            let first = await frames.next()
            XCTAssertEqual(first.flatMap(SurfacePaste.init), .available(true))
            let clipboard = String(repeating: "é🙂\n", count: 2048)
            viewer.send(SurfaceControl.input(.paste(clipboard)).encoded)
            while let frame = await frames.next() {
                if let paste = SurfacePaste(frame) { XCTAssertEqual(paste, .accepted); break }
            }
            XCTAssertEqual(host.pasted, [Data(clipboard.utf8)])
            XCTAssertFalse(host.commands.contains { $0.contains(clipboard) })
            if template == "macos" {
                XCTAssertTrue(host.commands.contains { $0.contains("LC_ALL=en_US.UTF-8") && $0.contains("/usr/bin/pbcopy") })
            }
            XCTAssertEqual(host.screen.shortcuts, template == "windows" ? [] : [template == "macos"])
            XCTAssertTrue(host.screen.applied.isEmpty)
        }
    }

    /// A person sees Windows' screen live, from the machine's own display, and can work alongside a bot.
    func testWindowsIsShownLiveFromItsScreen() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host, openH264: try ciscosOpenH264())
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }

        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0], held: true), viewer = SurfaceSocket(fd: fds[1])
        let opened = await computers.surface(ComputerRequest(.surfaceStream, computerID: made.id), peer: peer, socket: companion)
        XCTAssertNil(opened.error)
        companion.start(with: try JSONEncoder().encode(opened))
        var frames = viewer.frames.makeAsyncIterator()
        _ = await frames.next()  // The answer.
        let next = await frames.next()
        let packet = try XCTUnwrap(SurfacePacket.decode(try XCTUnwrap(next))?.first)
        XCTAssertTrue(packet.keyFrame)
        XCTAssertEqual(packet.width, 160)
        XCTAssertEqual(packet.height, 120)

        viewer.send(SurfaceControl.input(.paste("unavailable")).encoded)
        viewer.send(SurfaceControl.input(.text("hi")).encoded)
        try await waitUntil { host.screen.applied == [.text("hi")] }
        XCTAssertTrue(host.pasted.isEmpty)

        var open = ComputerRequest(.terminalOpen, computerID: made.id)
        open.agentID = UUID()
        let shell = try await computers.handle(open, peer: peer).terminalID
        XCTAssertNotNil(shell)
        viewer.close()
    }

    /// A person browsing a Windows computer's files, as Files does on the Mac: its home, found as transfers find it,
    /// listed in Windows' paths as the Mac shows them, and a file renamed there.
    func testAPersonBrowsesAndChangesAWindowsComputersFiles() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        host.put("C:\\Users\\agent\\notes.txt", Data("hi".utf8))

        var list = ComputerRequest(.fileList, computerID: made.id)
        list.path = "~"
        let listed = try await computers.handle(list, peer: peer)
        XCTAssertEqual(listed.path, "/C/Users/agent")
        XCTAssertEqual(listed.files, [RemoteFile(name: "notes.txt", kind: "file", size: 2, modified: 1, version: "2:1")])

        var rename = ComputerRequest(.fileChange, computerID: made.id)
        rename.path = "~/notes.txt"; rename.change = "rename"; rename.destination = "/C/Users/agent/renamed.txt"
        _ = try await computers.handle(rename, peer: peer)
        XCTAssertEqual(Array(host.files.keys), ["C:\\Users\\agent\\renamed.txt"])
    }

    /// A Windows or macOS computer's card shows its screen, as on the Mac, unless a terminal is asked for.
    func testAWindowsCardShowsItsScreen() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }

        var preview = ComputerRequest(.preview, computerID: made.id)
        preview.agentID = UUID()
        let card = try await computers.handle(preview, peer: peer)
        XCTAssertEqual(card.view, "web")
        XCTAssertEqual(card.computerID, made.id)
        XCTAssertEqual(Array(card.previewImage?.prefix(2) ?? Data()), [0xFF, 0xD8], "A JPEG")

        preview.view = "terminal"
        do {
            _ = try await computers.handle(preview, peer: peer)
            XCTFail("A terminal card without a terminal")
        } catch {}
    }

    /// An agent older than the one ncomputerd brings is replaced, as Noodle Computer replaces it on the Mac, once a
    /// run, so one that does not build is not tried again and again.
    func testAnOlderAgentIsUpdatedOnce() async throws {
        let host = StandInAgentHost()
        host.agentVersion = "2"
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { host.agentUpdates == 1 }
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(host.agentUpdates, 1)

        let current = StandInAgentHost()
        current.agentVersion = "test"
        let others = try LinuxComputers(data: data.appendingPathComponent("other"), windows: current)
        _ = try await create(others)
        try await waitUntil { current.isInstalling }
        current.finish()
        try await waitUntil { try await others.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(current.agentUpdates, 0, "One already current is left alone")
    }

    /// A stopped Windows computer's disk grows, never shrinks, as on the Mac; Windows takes the space into C: when it
    /// next starts, as it does on the Mac each time it starts.
    func testAWindowsDiskGrowsAndWindowsTakesTheSpace() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { host.commands.contains(WindowsDisk.extendSystemDrive) }
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)
        let size = try XCTUnwrap(try computers.library.load().first?.diskGiB)

        var change = ComputerRequest(.update, computerID: made.id)
        change.computer = ComputerDraft(name: "Build box", diskGiB: size - 1)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Shrank a disk")
        } catch { XCTAssertEqual(error.localizedDescription, "A computer’s disk capacity cannot shrink.") }
        change.computer = ComputerDraft(name: "Build box", diskGiB: size + 64)
        _ = try await computers.handle(change, peer: peer)
        XCTAssertEqual(host.grown, [size + 64])
        XCTAssertEqual(try computers.library.load().first?.diskGiB, size + 64)
    }

    /// Windows comes up running with no bot behind it, once installed or still running when ncomputerd starts again;
    /// left unused, its bots are asked to stop it, as a computer a bot started and left is.
    func testWindowsLeftRunningByItselfIsReportedToItsBots() async throws {
        let host = StandInAgentHost()
        var clock = Date()
        let computers = try LinuxComputers(data: data, windows: host)
        computers.now = { clock }
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        _ = try await computers.handle(ComputerRequest(.idle), peer: peer)  // Its install notice.
        clock = clock.addingTimeInterval(31 * 60)
        var told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle ?? []
        XCTAssertEqual(told.map(\.computerID), [made.id])
        XCTAssertEqual(told.first?.assigned, true)
        XCTAssertTrue(told.first?.note.hasPrefix("Build box has been running for 31 minutes") == true, told.first?.note ?? "")

        // ncomputerd starts again; Windows ran on.
        let again = try LinuxComputers(data: data, windows: host)
        again.now = { clock }
        clock = clock.addingTimeInterval(31 * 60)
        told = try await again.handle(ComputerRequest(.idle), peer: peer).idle ?? []
        XCTAssertEqual(told.map(\.computerID), [made.id])
    }

    /// Windows runs on while ncomputerd restarts; the next call reaches it again, as start would, rather than calling it
    /// stopped while it runs.
    func testWindowsStillRunningAfterARestartIsReachedAgain() async throws {
        let host = StandInAgentHost()
        let first = try LinuxComputers(data: data, windows: host)
        let made = try await create(first)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await first.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }

        let again = try LinuxComputers(data: data, windows: host)
        var open = ComputerRequest(.terminalOpen, computerID: made.id)
        open.agentID = UUID()
        let terminal = try await again.handle(open, peer: peer).terminalID
        XCTAssertNotNil(terminal)
        XCTAssertEqual(host.started, 0, "Reached, not started again")
    }

    /// Only ncomputerd judges an installation under way: ncomputerctl, which reads the computers without running any,
    /// leaves it be rather than calling it stopped and telling its bots it failed.
    func testOnlyNcomputerdJudgesAnInstallationUnderWay() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }

        let administrator = try LinuxComputers(data: data)
        XCTAssertEqual(try administrator.library.load().first?.id, made.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: computers.library.directory(for: made.id).appendingPathComponent("failed").path))
        let told = try await administrator.handle(ComputerRequest(.idle), peer: peer).idle ?? []
        XCTAssertEqual(told.count, 0, "Its bots are not told it failed")
        host.finish()
    }

    func testAnInstallationThatFailsSaysWhy() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        _ = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.fail("The download did not match Microsoft's checksum.")
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Needs attention" }
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle?.first?.note
        XCTAssertEqual(told, "Build box could not install Windows: The download did not match Microsoft's checksum. Ask whoever made it to delete it and make another.")
        var start = ComputerRequest(.start, computerID: try computers.library.load().first?.id)
        start.agentID = UUID()
        do {
            _ = try await computers.handle(start, peer: peer)
            XCTFail("Started a computer whose installation failed")
        } catch { XCTAssertEqual(error.localizedDescription, "Windows did not install: The download did not match Microsoft's checksum. Delete this computer and make another.") }
    }

    /// An installation ncomputerd was doing when it stopped does not carry on: the computer needs attention, says why,
    /// and its bots are told once, not again after every restart.
    func testAnInstallationCutShortNeedsAttentionAndItsBotsAreToldOnce() async throws {
        let computers = try LinuxComputers(data: data, windows: StandInAgentHost())
        let made = try await create(computers)
        let restarted = try LinuxComputers(data: data, windows: StandInAgentHost())
        let state = try await restarted.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(state, "Needs attention")
        let told = try await restarted.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told?.map(\.note), ["Build box could not install Windows: ncomputerd stopped while it installed. Ask whoever made it to delete it and make another."])
        XCTAssertEqual(told?.first?.assigned, true)
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        do {
            _ = try await restarted.handle(start, peer: peer)
            XCTFail("Started a computer whose installation was cut short")
        } catch { XCTAssertEqual(error.localizedDescription, "Windows did not install: ncomputerd stopped while it installed. Delete this computer and make another.") }

        let again = try LinuxComputers(data: data, windows: StandInAgentHost())
        let later = try await again.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(later, [], "Told once")
        do {
            _ = try await again.handle(start, peer: peer)
            XCTFail("Started after another restart")
        } catch { XCTAssertTrue(error.localizedDescription.contains("ncomputerd stopped while it installed"), "The reason is kept") }
    }

    /// A notice waiting to be collected is kept, so a restart of ncomputerd does not lose it.
    func testANoticeWaitingSurvivesARestart() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        let restarted = try LinuxComputers(data: data, windows: host)
        let told = try await restarted.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told?.map(\.computerID), [made.id])
        let again = try await LinuxComputers(data: data, windows: host).handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(again, [], "Told once")
    }

    /// An installation whose Windows still runs when ncomputerd restarts is watched still, not given up on.
    func testAnInstallationUnderWayCarriesOnAfterARestart() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.keepRunningWhileInstalling(computers.library.directory(for: made.id))

        let restarted = try LinuxComputers(data: data, windows: host)
        let state = try await restarted.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(state, "Setting up Windows")
        try await waitUntil { host.isResuming }
        host.finishResuming()
        try await waitUntil { try await restarted.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        XCTAssertEqual(try restarted.library.load().first?.installationComplete, true)
        let told = try await restarted.handle(ComputerRequest(.idle), peer: peer).idle?.first?.note
        XCTAssertEqual(told, "Build box finished installing Windows and is running. You can use it now.")
    }

    func testItsMakerDeletesItWithEverythingItKept() async throws {
        let host = StandInAgentHost()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        try await waitUntil { host.isInstalling }
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        _ = try await computers.handle(ComputerRequest(.delete, computerID: made.id), peer: peer)
        XCTAssertEqual(try computers.library.load().count, 0)
        XCTAssertEqual(host.stopped, 1, "It stops first")
        XCTAssertFalse(FileManager.default.fileExists(atPath: computers.library.directory(for: made.id).path))
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }
}
