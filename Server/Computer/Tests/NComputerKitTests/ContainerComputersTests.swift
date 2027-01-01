// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerContainers
import ComputerCore
import ComputerService
import Foundation
import Glibc
import SurfaceWire
import SurfaceEncoding
import Synchronization
import XCTest
@testable import NComputerKit

/// Linux container computers as ncomputerd's clients see them: the Mac's Desktop and Shell, offered where this machine
/// can run them, made for whoever asks and ready once made, as on the Mac. A stand-in host takes Cloud Hypervisor's
/// place.
@MainActor final class ContainerComputersTests: XCTestCase {
    private var data: URL!
    private let peer = "uid:\(getuid())"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: data)
    }

    private func create(_ computers: LinuxComputers, template: String = "shell") async throws -> RemoteComputer {
        var request = ComputerRequest(.create)
        request.computer = ComputerDraft(template: template, name: "Tools", description: "For builds", symbol: "terminal", colour: 2)
        let made = try await computers.handle(request, peer: peer).computers?.first
        return try XCTUnwrap(made)
    }

    func testTheDesktopAndShellAreOfferedBesideWindowsAsTheMacOffersThem() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers())
        let templates = try await computers.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ContainerRegistry.bundled.templates.map(\.id))
        XCTAssertEqual(Set(templates?.map(\.id) ?? []), ["desktop", "shell"])
        let shell = try XCTUnwrap(ContainerRegistry.bundled.templates.first { $0.id == "shell" })
        XCTAssertEqual(templates?.first { $0.id == "shell" }?.name, shell.name)
        XCTAssertEqual(templates?.first { $0.id == "shell" }?.description, shell.description)

        let unable = StandInContainers()
        unable.problem = "This machine has no KVM."
        let elsewhere = try LinuxComputers(data: data, containers: unable)
        do {
            _ = try await elsewhere.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered a Shell where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM.") }
        let withWindows = try LinuxComputers(data: data, windows: StandInWindowsHost(), containers: unable)
        let offered = try await withWindows.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(offered?.map(\.id), ["windows"], "What it can run, without what it cannot")
        let both = try LinuxComputers(data: data, windows: StandInWindowsHost(), containers: StandInContainers())
        let all = try await both.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(all?.map(\.id), ["windows", "desktop", "shell"])
        do {
            _ = try await create(elsewhere)
            XCTFail("Made where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM.") }
    }

    func testAShellIsReadyOnceMadeAndBotsUseIt() async throws {
        let host = StandInContainers()
        let computers = try LinuxComputers(data: data, containers: host)
        let made = try await create(computers)
        XCTAssertEqual(made.name, "Tools")
        XCTAssertEqual(made.description, "For builds")
        XCTAssertEqual(made.state, "Stopped")
        let kept = try XCTUnwrap(try computers.library.load().first)
        XCTAssertEqual(kept.kind, .container)
        XCTAssertEqual(kept.template?.id, "shell")
        XCTAssertEqual(host.prepared, [kept.id], "Its image is downloaded and its disks made before it is listed")

        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)
        XCTAssertEqual(host.started, 1)
        let running = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(running, "Running")
        var open = start
        open.operation = .terminalOpen
        let opened = try await computers.handle(open, peer: peer).terminalID
        var write = start
        write.operation = .terminalWrite
        write.terminalID = try XCTUnwrap(opened)
        write.data = Data("uname\n".utf8)
        _ = try await computers.handle(write, peer: peer)
        var read = write
        read.operation = .terminalRead
        read.data = nil
        read.offset = 0
        let echoed = try await computers.handle(read, peer: peer).data
        XCTAssertEqual(String(decoding: echoed ?? Data(), as: UTF8.self), "uname\n")

        var upload = start
        upload.operation = .fileUpload
        upload.transferID = UUID()
        upload.path = "/workspace/notes.txt"
        try Data("for Linux".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        let sent = try await computers.handle(upload, peer: peer).byteCount
        XCTAssertEqual(sent, 9)
        XCTAssertEqual(host.files["/workspace/notes.txt"], Data("for Linux".utf8))
        var download = upload
        download.operation = .fileDownload
        download.transferID = UUID()
        let staged = try ComputerTransferFiles.staging(root: computers.transfers, id: download.transferID!, create: true)
        let received = try await computers.handle(download, peer: peer).byteCount
        XCTAssertEqual(received, 9)
        XCTAssertEqual(try Data(contentsOf: staged), Data("for Linux".utf8))

        // ~ is the computer's home, which the computer says.
        upload.transferID = UUID()
        upload.path = "~/.ssh/key.pem"
        try Data("key".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        let landed = try await computers.handle(upload, peer: peer).path
        XCTAssertEqual(landed, "/home/agent/.ssh/key.pem")
        XCTAssertEqual(host.files["/home/agent/.ssh/key.pem"], Data("key".utf8))

        var stop = start
        stop.operation = .stop
        let stopped = try await computers.handle(stop, peer: peer).computers?.first?.state
        XCTAssertEqual(stopped, "Stopped")
        XCTAssertEqual(host.stopped, 1)

        // Clients make them, so they delete them too.
        _ = try await computers.handle(start, peer: peer)
        _ = try await computers.handle(ComputerRequest(.delete, computerID: made.id), peer: peer)
        XCTAssertEqual(host.stopped, 2, "It stops first")
        XCTAssertEqual(try computers.library.load().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: computers.library.directory(for: made.id).path))
    }

    /// One whose image cannot be had leaves nothing behind, and the client hears why.
    func testAShellWhoseImageCannotBeHadIsNotKept() async throws {
        let host = StandInContainers()
        host.preparation = "Could not download the image."
        let computers = try LinuxComputers(data: data, containers: host)
        do {
            _ = try await create(computers)
            XCTFail("Kept a computer that could not be made")
        } catch { XCTAssertEqual(error.localizedDescription, "Could not download the image.") }
        XCTAssertEqual(try computers.library.load().count, 0)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: computers.library.root.path).filter { $0.hasPrefix(".") || UUID(uuidString: $0) != nil }
        XCTAssertEqual(leftovers, [])
    }

    func testDesktopPasteWaitsForAFrameAndTracksTheHelperReturning() async throws {
        _ = try ciscosOpenH264()
        let connections = Mutex<[FileHandle]>([])
        let surface = DesktopSurfaceConnection {
            try connections.withLock { handles in
                guard !handles.isEmpty else { throw ComputerError("Desktop starting") }
                return handles.removeFirst()
            }
        }
        func connect() throws -> FileHandle {
            var fds = [Int32](repeating: -1, count: 2)
            XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
            let helper = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
            try helper.write(contentsOf: [UInt32(160), 120, 0].withUnsafeBytes { Data($0) })
            connections.withLock { $0.append(FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)) }
            return helper
        }
        let streamer = SurfaceStreamer(surface: surface)
        var fds = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let viewer = SurfaceSocket(fd: fds[0])
        streamer.attach(SurfaceSocket(fd: fds[1]))
        var updates = [SurfacePaste]()
        let reading = Task {
            for await frame in viewer.frames {
                if let status = SurfacePaste(frame) { updates.append(status) }
            }
        }
        defer { reading.cancel(); viewer.close(); streamer.stop() }
        viewer.send(SurfaceControl.input(.paste("discard")).encoded)
        try await waitUntil { !updates.isEmpty }
        guard case .failed = updates.first else { return XCTFail("Pasted before the helper connected") }
        let first = try connect()
        try await waitUntil { updates.last == .available(true) }
        // End this helper session with an invalid frame. A new dial cannot succeed until the next connect.
        try first.write(contentsOf: Data(repeating: 0, count: 12))
        try await waitUntil { updates.last == .available(false) }
        let second = try connect()
        try await waitUntil { updates.last == .available(true) }
        XCTAssertEqual(Array(updates.dropFirst()), [.available(true), .available(false), .available(true)])
        streamer.stop()
        try second.write(contentsOf: Data(repeating: 0, count: 12))
    }

    /// A person watching a Desktop sees it live, as H.264 from its surface, while a bot uses its shell.
    func testADesktopIsShownLiveAndItsCardIsAPicture() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers(), openH264: try ciscosOpenH264())
        let made = try await create(computers, template: "desktop")
        XCTAssertEqual(made.hasWebDisplay, true)
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)

        var preview = start
        preview.operation = .preview
        let card = try await computers.handle(preview, peer: peer)
        XCTAssertEqual(card.view, "web")
        XCTAssertEqual(Array(card.previewImage?.prefix(2) ?? Data()), [0xFF, 0xD8], "A JPEG")

        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0], held: true), viewer = SurfaceSocket(fd: fds[1])
        var watch = ComputerRequest(.surfaceStream, computerID: made.id)
        watch.agentID = start.agentID
        let opened = await computers.surface(watch, peer: peer, socket: companion)
        XCTAssertNil(opened.error)
        companion.start(with: try JSONEncoder().encode(opened))
        var frames = viewer.frames.makeAsyncIterator()
        _ = await frames.next()  // The answer.
        let capability = await frames.next()
        XCTAssertEqual(capability.flatMap(SurfacePaste.init), .available(true))
        let next = await frames.next()
        let video = try XCTUnwrap(next)
        let packet = try XCTUnwrap(SurfacePacket.decode(video)?.first)
        XCTAssertTrue(packet.keyFrame)
        XCTAssertEqual(packet.width, 160)
        XCTAssertEqual(packet.height, 120)
        XCTAssertEqual(packet.parameterSets.count, 2)

        // What the person types reaches the desktop.
        viewer.send(SurfaceControl.input(.text("hi")).encoded)
        try await waitUntil { StandInDesktop.typed.withLock { $0 } == ["hi"] }
        let long = String(repeating: "é🙂\n", count: 1024)
        viewer.send(SurfaceControl.input(.paste(long)).encoded)
        try await waitUntil { StandInDesktop.pasted.withLock { $0 } == [long] }

        var open = start
        open.operation = .terminalOpen
        let shell = try await computers.handle(open, peer: peer).terminalID
        XCTAssertNotNil(shell)
        viewer.close()
    }

    /// A newer image is checked for as the Mac checks, and marked; the computer moves to it only when ncomputerd's
    /// administrator asks, as a person presses Update on the Mac. Bots wait meanwhile, and a running computer runs
    /// again afterwards.
    func testANewerImageIsMarkedAndTakenOnlyWhenTheAdministratorAsks() async throws {
        let host = StandInContainers()
        let computers = try LinuxComputers(data: data, containers: host)
        let made = try await create(computers)
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)

        await computers.checkImageUpdates()
        XCTAssertFalse(computers.imageUpdateAvailable(made.id))
        host.outdated.insert(made.id)
        await computers.checkImageUpdates()
        XCTAssertTrue(computers.imageUpdateAvailable(made.id))
        XCTAssertEqual(host.updated, [], "Marked, not taken")

        do {
            _ = try await computers.handle(ComputerRequest(.updateImage, computerID: made.id), peer: "uid:4242")
            XCTFail("Someone else updated it")
        } catch { XCTAssertEqual(error.localizedDescription, "Only ncomputerd's administrator updates a computer's image, with ncomputerctl update.") }

        host.holdUpdate = true
        let updating = Task { try await computers.handle(ComputerRequest(.updateImage, computerID: made.id), peer: peer) }
        try await waitUntil { host.isUpdating }
        XCTAssertEqual(host.stopped, 1, "It stops first")
        let state = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(state, "Preparing the image… 40%")
        do {
            _ = try await computers.handle(start, peer: peer)
            XCTFail("A bot started it while it updated")
        } catch { XCTAssertEqual(error.localizedDescription, "This computer is updating its image. Try again when it finishes.") }
        host.finishUpdate()
        let answer = try await updating.value
        XCTAssertEqual(answer.message, "The computer image is up to date.")
        XCTAssertEqual(host.updated, [made.id])
        XCTAssertFalse(computers.imageUpdateAvailable(made.id))
        XCTAssertEqual(host.started, 2, "It runs again, as it did")
        XCTAssertEqual(answer.computers?.first?.state, "Running")
    }

    /// What an update says: already current, moved to another system with only people's files kept, or not done at
    /// all, leaving the computer as it was.
    func testAnUpdateSaysWhatItDidAndAFailedOneChangesNothing() async throws {
        let host = StandInContainers()
        let computers = try LinuxComputers(data: data, containers: host)
        let made = try await create(computers)
        let update = ComputerRequest(.updateImage, computerID: made.id)

        var answer = try await computers.handle(update, peer: peer)
        XCTAssertEqual(answer.message, "The computer image is already up to date.")
        XCTAssertEqual(host.started, 0, "A stopped computer stays stopped")
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)
        answer = try await computers.handle(update, peer: peer)
        XCTAssertEqual(answer.message, "The computer image is already up to date.")
        XCTAssertEqual(host.stopped, 0, "A running computer whose image is current is left running")
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)

        host.outdated.insert(made.id)
        host.movesSystem = true
        answer = try await computers.handle(update, peer: peer)
        XCTAssertEqual(answer.message, "The computer image is up to date. It runs on another system now, so only home folders and /workspace were kept; install again any programs you added.")

        host.outdated.insert(made.id)
        await computers.checkImageUpdates()
        host.updateFailure = "The registry is down."
        do {
            _ = try await computers.handle(update, peer: peer)
            XCTFail("Updated")
        } catch { XCTAssertEqual(error.localizedDescription, "The image could not be updated. The computer is unchanged.\n\nThe registry is down.") }
        XCTAssertTrue(computers.imageUpdateAvailable(made.id), "Still to take")
        let after = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(after, "Stopped")
    }

    /// Bots keep working while a person watches. They cannot stop the computer and their shells stay open.
    func testWhileAPersonWatchesBotsCanWorkButCannotStopTheComputer() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers(), openH264: try ciscosOpenH264())
        var clock = Date()
        computers.now = { clock }
        let made = try await create(computers, template: "desktop")
        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)
        var open = start
        open.operation = .terminalOpen
        let opened = try await computers.handle(open, peer: peer).terminalID
        let terminal = try XCTUnwrap(opened)

        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0], held: true), viewer = SurfaceSocket(fd: fds[1])
        let answer = await computers.surface(ComputerRequest(.surfaceStream, computerID: made.id), peer: peer, socket: companion)
        guard answer.error == nil else { return XCTFail(answer.error ?? "") }
        companion.start(with: try JSONEncoder().encode(answer))
        var frames = viewer.frames.makeAsyncIterator()
        _ = await frames.next()
        _ = await frames.next()

        var stop = start
        stop.operation = .stop
        do {
            _ = try await computers.handle(stop, peer: peer)
            XCTFail("A bot stopped it while a person watched")
        } catch { XCTAssertEqual(error.localizedDescription, "A person is using this computer right now. Try again when they're done.") }

        var shell = start
        shell.terminalID = terminal
        shell.operation = .terminalResize
        shell.columns = 90
        shell.rows = 30
        _ = try await computers.handle(shell, peer: peer)
        shell.operation = .terminalWrite
        shell.data = Data("uname\n".utf8)
        _ = try await computers.handle(shell, peer: peer)

        var upload = start
        upload.operation = .fileUpload
        upload.path = "/home/agent/notes.txt"
        upload.transferID = UUID()
        try Data("for later".utf8).write(to: try ComputerTransferFiles.staging(root: computers.transfers, id: upload.transferID!, create: true))
        let moved = try await computers.handle(upload, peer: peer).byteCount
        XCTAssertEqual(moved, 9)
        var download = upload
        download.operation = .fileDownload
        for agent in [start.agentID, nil] {
            download.agentID = agent
            download.transferID = UUID()
            let staged = try ComputerTransferFiles.staging(root: computers.transfers, id: download.transferID!, create: true)
            _ = try await computers.handle(download, peer: peer)
            XCTAssertEqual(try Data(contentsOf: staged), Data("for later".utf8))
        }

        clock = clock.addingTimeInterval(7 * 60 * 60)
        await computers.sweep()
        let nudges = try await computers.handle(ComputerRequest(.idle), peer: peer).idle ?? []
        XCTAssertEqual(nudges.count, 0, "Not nudged to stop it")
        var read = start
        read.operation = .terminalRead
        read.terminalID = terminal
        read.offset = 0
        let echoed = try await computers.handle(read, peer: peer).data
        XCTAssertEqual(echoed, shell.data)
        viewer.close()
        try await waitUntil { (try? await computers.handle(stop, peer: self.peer)) != nil }
    }

    /// ncomputerd's administrator changes what a stopped computer runs with, as a person does in Noodle Computer's
    /// window on the Mac; it takes effect at its next start. A container's disk keeps its size, as on the Mac.
    func testTheAdministratorChangesAStoppedComputersResources() async throws {
        let host = StandInContainers()
        let computers = try LinuxComputers(data: data, containers: host)
        let made = try await create(computers)
        var change = ComputerRequest(.update, computerID: made.id)
        change.computer = ComputerDraft(name: "Tools", cpus: 1, memoryGiB: 1, networkEnabled: false)
        do {
            _ = try await computers.handle(change, peer: "uid:4242")
            XCTFail("Someone else changed its resources")
        } catch { XCTAssertEqual(error.localizedDescription, "Only ncomputerd's administrator changes a computer's resources, with ncomputerctl set.") }
        _ = try await computers.handle(change, peer: peer)
        let saved = try XCTUnwrap(try computers.library.load().first)
        XCTAssertEqual(saved.cpuCount, 1)
        XCTAssertEqual(saved.memoryGiB, 1)
        XCTAssertFalse(saved.networkEnabled)

        var start = ComputerRequest(.start, computerID: made.id)
        start.agentID = UUID()
        _ = try await computers.handle(start, peer: peer)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Changed a running computer")
        } catch { XCTAssertEqual(error.localizedDescription, "Stop the computer before changing its resources.") }
        _ = try await computers.handle(ComputerRequest(.stop, computerID: made.id), peer: peer)

        change.computer = ComputerDraft(name: "Tools", diskGiB: saved.diskGiB + 10)
        _ = try await computers.handle(change, peer: peer)
        XCTAssertEqual(host.grown, [saved.diskGiB + 10], "A container's disk grows too")
        XCTAssertEqual(try computers.library.load().first?.diskGiB, saved.diskGiB + 10)
        change.computer = ComputerDraft(name: "Tools", diskGiB: saved.diskGiB)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Shrank a disk")
        } catch { XCTAssertEqual(error.localizedDescription, "A computer’s disk capacity cannot shrink.") }
        change.computer = ComputerDraft(name: "Tools", cpus: ProcessInfo.processInfo.activeProcessorCount + 1)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Gave it more CPUs than the machine has")
        } catch { XCTAssertEqual(error.localizedDescription, "The requested CPU or memory allocation exceeds this machine’s limits.") }
        change.computer = ComputerDraft(name: "Tools", memoryGiB: 0)
        do {
            _ = try await computers.handle(change, peer: peer)
            XCTFail("Gave it no memory")
        } catch {}
        XCTAssertEqual(try computers.library.load().first?.cpuCount, 1, "A refused change changes nothing")
    }

    /// An edit changes what it names; a description it leaves out stays, as on the Mac.
    func testAnEditKeepsWhatItLeavesOut() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers())
        let made = try await create(computers)
        var update = ComputerRequest(.update, computerID: made.id)
        update.computer = ComputerDraft(name: "Renamed")
        let edited = try await computers.handle(update, peer: peer).computers?.first
        XCTAssertEqual(edited?.name, "Renamed")
        XCTAssertEqual(edited?.description, "For builds")
    }

    /// A person opens their own shell in a computer from a device, over a stream of its own: a stopped computer starts,
    /// what they type comes back from the shell, and leaving closes it.
    func testAPersonOpensTheirOwnShellOverAStream() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers())
        let made = try await create(computers)
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        let companion = SurfaceSocket(fd: fds[0], held: true), viewer = SurfaceSocket(fd: fds[1])
        var open = ComputerRequest(.terminalStream, computerID: made.id)
        open.columns = 100; open.rows = 30
        let answer = await computers.surface(open, peer: peer, socket: companion)
        XCTAssertNil(answer.error)
        companion.start(with: try JSONEncoder().encode(answer))
        var frames = viewer.frames.makeAsyncIterator()
        _ = await frames.next()  // The answer.
        viewer.send(TerminalInput.keys(Data("ls\n".utf8)).encoded)
        let echoed = await frames.next()
        XCTAssertEqual(echoed, Data("ls\n".utf8))
        let running = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(running, "Running")
        viewer.close()
    }

    /// A computer without a screen is not shown live, nor started for it: people open a terminal of their own.
    func testAShellHasNothingToWatch() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers())
        let made = try await create(computers)
        XCTAssertEqual(made.hasWebDisplay, false)
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds), 0)
        defer { close(fds[1]) }
        let answer = await computers.surface(ComputerRequest(.surfaceStream, computerID: made.id), peer: peer, socket: SurfaceSocket(fd: fds[0]))
        XCTAssertEqual(answer.error, "This computer has no screen to watch.")
        let state = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(state, "Stopped")
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }

    func testADesktopIsMadeAsTheMacMakesIt() async throws {
        let computers = try LinuxComputers(data: data, containers: StandInContainers())
        let made = try await create(computers, template: "desktop")
        let kept = try XCTUnwrap(try computers.library.load().first { $0.id == made.id })
        XCTAssertTrue(kept.hasDesktop)
        XCTAssertEqual(kept.memoryGiB, ContainerRegistry.bundled.templates.first { $0.id == "desktop" }?.defaultMemoryGiB)
        do {
            _ = try await create(computers, template: "kali")
            XCTFail("Made a kind the catalogue does not have")
        } catch { XCTAssertEqual(error.localizedDescription, "This Noodle Computer does not make that kind of computer.") }
    }
}

/// Cloud Hypervisor's place in a test: its computers echo a shell and keep files in memory.
@MainActor private final class StandInContainers: ContainerHost {
    var problem: String?
    var preparation: String?
    private(set) var prepared: [UUID] = []
    private(set) var started = 0, stopped = 0
    var files: [String: Data] = [:]

    func unavailable() -> String? { problem }

    func prepare(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        progress("Downloading")
        if let preparation { throw ComputerBridgeError(preparation) }
        try Data().write(to: folder.appendingPathComponent("disk"))
        prepared.append(computer.id)
    }

    /// Computers whose image has a newer version.
    var outdated: Set<UUID> = []
    var movesSystem = false
    var updateFailure: String?
    var holdUpdate = false
    private(set) var updated: [UUID] = []
    private var gate: CheckedContinuation<Void, Never>?
    var isUpdating: Bool { gate != nil }
    func finishUpdate() { gate?.resume(); gate = nil }

    func isCurrent(_ computer: Computer, in folder: URL) async throws -> Bool { !outdated.contains(computer.id) }

    private(set) var grown: [Int] = []
    func growDisk(_ computer: Computer, in folder: URL, to gibibytes: Int) async throws { grown.append(gibibytes) }

    func updateImage(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> ImageUpdate {
        progress("Preparing the image… 40%")
        if holdUpdate { await withCheckedContinuation { gate = $0 } }
        if let updateFailure { throw ComputerBridgeError(updateFailure) }
        guard outdated.remove(computer.id) != nil else { return .alreadyCurrent }
        updated.append(computer.id)
        return movesSystem ? .movedSystem : .updated
    }

    func start(_ computer: Computer, in folder: URL) async throws -> any ComputerRun {
        started += 1
        return Run(host: self, desktop: computer.hasDesktop ? StandInDesktop() : nil)
    }

    final class Run: ComputerRun {
        let host: StandInContainers
        let desktop: StandInDesktop?
        var onEnd: (() -> Void)?
        init(host: StandInContainers, desktop: StandInDesktop?) { self.host = host; self.desktop = desktop }
        var surface: DesktopSurfaceConnection? { desktop?.connection }
        func openShell() async throws -> any ComputerShell { Echo() }
        func upload(_ staging: URL, to path: String) async throws -> Int64 {
            let data = try Data(contentsOf: staging)
            host.files[path] = data
            return Int64(data.count)
        }
        func list(_ path: String) async throws -> [RemoteFile] {
            host.files.keys.filter { ($0 as NSString).deletingLastPathComponent == path }
                .map { RemoteFile(name: ($0 as NSString).lastPathComponent, kind: "file", size: Int64(host.files[$0]!.count), modified: 0, version: "") }
        }
        func change(_ operation: String, path: String, destination: String?, version: String?) async throws {
            if operation == "remove" { host.files[path] = nil }
        }
        func download(_ path: String, to staging: URL) async throws -> Int64 {
            let data = try XCTUnwrap(host.files[path])
            try data.write(to: staging)
            return Int64(data.count)
        }
        func close() { host.stopped += 1 }
        func home() async throws -> String { "/home/agent" }
    }

    final class Echo: ReplayedShell {
        let id = UUID()
        var exited = false
        var replay = TerminalReplay()
        func write(_ data: Data) async throws { replay.append(data) }
        func resize(columns: Int, rows: Int) async throws {}
        func close() async { exited = true }
    }
}

/// A machine that runs Windows, for what is offered beside it.
@MainActor private final class StandInWindowsHost: AgentHost {
    func unavailable() -> String? { nil }
    func install(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent { throw CancellationError() }
    func awaitInstallation(in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func isRunning(in folder: URL) -> Bool { false }
    func connect(in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func stop(in folder: URL) async {}
    func screen(in folder: URL) -> (any MachineScreen)? { nil }
    var agentVersion: String? { nil }
    func updateAgent(_ agent: WindowsAgent) async throws {}
    func growDisk(in folder: URL, to gibibytes: Int) async throws {}
}

/// A Desktop image's desktop-surface helper in a test: a 160x120 screen of stripes, every frame the whole of it.
private final class StandInDesktop: @unchecked Sendable {
    let connection: DesktopSurfaceConnection
    /// Text typed into any stand-in desktop.
    static let typed = Mutex<[String]>([])
    static let pasted = Mutex<[String]>([])

    init() {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds)
        let ours = fds[0], guest = fds[1]
        connection = DesktopSurfaceConnection { FileHandle(fileDescriptor: ours, closeOnDealloc: true) }
        Thread.detachNewThread {
            func take(_ count: Int) -> [UInt8]? {
                var bytes = [UInt8](repeating: 0, count: count), done = 0
                while done < count {
                    let got = bytes.withUnsafeMutableBytes { read(guest, $0.baseAddress! + done, count - done) }
                    if got <= 0 { return nil }
                    done += got
                }
                return bytes
            }
            func words(_ values: [UInt32]) -> [UInt8] { values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } } }
            let screen = words([160, 120, 1]) + words([0, 0, 160, 120]) + (0..<(160 * 120)).flatMap { $0 % 8 < 4 ? [UInt8](repeating: 230, count: 4) : [0, 0, 0, 0] }
            while let request = take(1)?.first {
                switch request {
                case 1: _ = screen.withUnsafeBytes { write(guest, $0.baseAddress, screen.count) }
                case 2: _ = take(9)
                case 3: _ = take(16)
                case 4: _ = take(4)
                default:
                    guard let length = take(4), let text = take(Int(length.withUnsafeBytes { $0.load(as: UInt32.self) })) else { return }
                    if request == 6 { StandInDesktop.pasted.withLock { $0.append(String(decoding: text, as: UTF8.self)) } }
                    if request == 5 { StandInDesktop.typed.withLock { $0.append(String(decoding: text, as: UTF8.self)) } }
                }
            }
        }
    }
}
