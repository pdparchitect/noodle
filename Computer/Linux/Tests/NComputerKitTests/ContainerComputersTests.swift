import ComputerBridge
import ComputerCore
import ComputerService
import Foundation
import XCTest
@testable import NComputerKit

/// Linux container computers as ncomputerd's clients see them: the Mac's Desktop and Shell, offered where this machine
/// can run them, made for whoever asks and ready once made, as on the Mac. A stand-in host takes Cloud Hypervisor's
/// place.
@MainActor final class ContainerComputersTests: XCTestCase {
    private var data: URL!
    private let peer = "uid:1000"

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

    func start(_ computer: Computer, in folder: URL) async throws -> any ComputerRun {
        started += 1
        return Run(host: self)
    }

    final class Run: ComputerRun {
        let host: StandInContainers
        var onEnd: (() -> Void)?
        init(host: StandInContainers) { self.host = host }
        func openShell() async throws -> any ComputerShell { Echo() }
        func upload(_ staging: URL, to path: String) async throws -> Int64 {
            let data = try Data(contentsOf: staging)
            host.files[path] = data
            return Int64(data.count)
        }
        func download(_ path: String, to staging: URL) async throws -> Int64 {
            let data = try XCTUnwrap(host.files[path])
            try data.write(to: staging)
            return Int64(data.count)
        }
        func close() { host.stopped += 1 }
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
@MainActor private final class StandInWindowsHost: WindowsHost {
    func unavailable() -> String? { nil }
    func install(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent { throw CancellationError() }
    func awaitInstallation(in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func isRunning(in folder: URL) -> Bool { false }
    func connect(in folder: URL) async throws -> WindowsAgent { throw CancellationError() }
    func stop(in folder: URL) async {}
}
