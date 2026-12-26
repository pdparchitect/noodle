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
        let computers = try LinuxComputers(data: data, windows: StandInWindows())
        let templates = try await computers.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ["windows"])
        XCTAssertEqual(templates?.first?.name, "Windows")

        let unable = StandInWindows()
        unable.problem = "This machine has no KVM."
        let elsewhere = try LinuxComputers(data: data, windows: unable)
        do {
            _ = try await elsewhere.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered Windows where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM.") }
    }

    func testAWindowsComputerInstallsInTheBackgroundAndThenBotsUseIt() async throws {
        let host = StandInWindows()
        let computers = try LinuxComputers(data: data, windows: host)
        let made = try await create(computers)
        XCTAssertEqual(made.name, "Build box")
        XCTAssertEqual(made.description, "Visual Studio")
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

    /// A person sees Windows' screen live, from the machine's own display, and what they do reaches it; bots wait
    /// meanwhile, as for a Desktop.
    func testWindowsIsShownLiveFromItsScreen() async throws {
        let host = StandInWindows()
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

        viewer.send(SurfaceControl.input(.text("hi")).encoded)
        try await waitUntil { host.screen.applied == [.text("hi")] }

        var open = ComputerRequest(.terminalOpen, computerID: made.id)
        open.agentID = UUID()
        do {
            _ = try await computers.handle(open, peer: peer)
            XCTFail("A bot used Windows while a person watched")
        } catch { XCTAssertEqual(error.localizedDescription, "A person is using this computer right now. Try again when they're done.") }
        viewer.close()
    }

    /// An agent older than the one ncomputerd brings is replaced, as Noodle Computer replaces it on the Mac, once a
    /// run, so one that does not build is not tried again and again.
    func testAnOlderAgentIsUpdatedOnce() async throws {
        let host = StandInWindows()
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

        let current = StandInWindows()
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
        let host = StandInWindows()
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
        let host = StandInWindows()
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
        let host = StandInWindows()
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
        let host = StandInWindows()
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
        let host = StandInWindows()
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
        let computers = try LinuxComputers(data: data, windows: StandInWindows())
        let made = try await create(computers)
        let restarted = try LinuxComputers(data: data, windows: StandInWindows())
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

        let again = try LinuxComputers(data: data, windows: StandInWindows())
        let later = try await again.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(later, [], "Told once")
        do {
            _ = try await again.handle(start, peer: peer)
            XCTFail("Started after another restart")
        } catch { XCTAssertTrue(error.localizedDescription.contains("ncomputerd stopped while it installed"), "The reason is kept") }
    }

    /// A notice waiting to be collected is kept, so a restart of ncomputerd does not lose it.
    func testANoticeWaitingSurvivesARestart() async throws {
        let host = StandInWindows()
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
        let host = StandInWindows()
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
        let host = StandInWindows()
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

/// QEMU's place in a test: it installs when told to, and its Windows is a stand-in agent that echoes a shell and keeps
/// files in memory.
@MainActor private final class StandInWindows: WindowsHost {
    var problem: String?
    private var installing: CheckedContinuation<Void, Error>?
    var progress: ((String) -> Void)?
    private var running: [URL: (WindowsAgent, StandInGuest)] = [:]
    private(set) var started = 0, stopped = 0
    private let storage = Files()
    var files: [String: Data] { storage.all }

    func unavailable() -> String? { problem }

    func install(_ computer: Computer, in folder: URL, progress: @escaping @MainActor (String) -> Void) async throws -> WindowsAgent {
        self.progress = progress
        try await withCheckedThrowingContinuation { installing = $0 }
        return try await boot(folder)
    }

    var isInstalling: Bool { installing != nil }
    func finish() { installing?.resume(); installing = nil }
    func fail(_ message: String) { installing?.resume(throwing: ComputerError(message)); installing = nil }

    func start(_ computer: Computer, in folder: URL) async throws -> WindowsAgent {
        started += 1
        return try await boot(folder)
    }

    /// The machine runs while it installs, as when ncomputerd restarted then.
    private var installingIn: Set<URL> = []
    func keepRunningWhileInstalling(_ folder: URL) { installingIn.insert(folder) }
    private var resuming: CheckedContinuation<Void, Never>?
    var isResuming: Bool { resuming != nil }
    func finishResuming() { resuming?.resume(); resuming = nil }

    func awaitInstallation(in folder: URL) async throws -> WindowsAgent {
        await withCheckedContinuation { resuming = $0 }
        installingIn.remove(folder)
        return try await boot(folder)
    }

    func isRunning(in folder: URL) -> Bool { running[folder] != nil || installingIn.contains(folder) }

    func connect(in folder: URL) async throws -> WindowsAgent {
        guard let agent = running[folder]?.0 else { throw ComputerError("Windows is not running.") }
        return agent
    }

    func stop(in folder: URL) async {
        if running.removeValue(forKey: folder) != nil { stopped += 1 }
    }

    private(set) var grown: [Int] = []
    func growDisk(in folder: URL, to gibibytes: Int) async throws { grown.append(gibibytes) }
    /// What the agent was asked to run.
    var commands: [String] { storage.commands }

    var agentVersion: String?
    private(set) var agentUpdates = 0
    func updateAgent(_ agent: WindowsAgent) async throws { agentUpdates += 1 }

    let screen = StandInScreen()
    func screen(in folder: URL) -> (any WindowsScreen)? { running[folder] == nil ? nil : screen }

    private func boot(_ folder: URL) async throws -> WindowsAgent {
        let agent = WindowsAgent()
        let storage = storage
        let guest = StandInGuest(agent.guest!) { frame, guest in
            switch frame.type {
            case 1:
                let request = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: String]
                storage.ran(request?["cmd"] ?? "")
                guest.send(102, channel: frame.channel, payload: withUnsafeBytes(of: Int32(0)) { Data($0) })
            case 2: guest.send(101, channel: frame.channel, payload: frame.payload)
            case 12: storage.begin(frame.channel, String(decoding: frame.payload, as: UTF8.self))
            case 14: storage.append(frame.channel, frame.payload)
            case 15: storage.end(frame.channel); guest.send(110, channel: frame.channel, payload: Data("true".utf8))
            case 18:
                let path = String(decoding: frame.payload, as: UTF8.self)
                guard let data = storage.all[path] else { guest.send(111, channel: frame.channel, payload: Data("No such file.".utf8)); return }
                let item = #"{"name":"f","kind":"file","size":\#(data.count),"modified":1,"version":"\#(data.count):1"}"#
                guest.send(110, channel: frame.channel, payload: Data(item.utf8))
            case 11:
                let request = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: String]
                guest.send(112, channel: frame.channel, payload: storage.all[request?["path"] ?? ""] ?? Data())
                guest.send(113, channel: frame.channel)
            default: break
            }
        }
        guest.hello()
        _ = try await agent.waitForHello()
        running[folder] = (agent, guest)
        return agent
    }

    /// What the stand-in Windows keeps, written from the agent's queue.
    final class Files: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String: Data] = [:]
        private var writing: [UInt32: (path: String, data: Data)] = [:]
        var all: [String: Data] { lock.withLock { kept } }
        func begin(_ channel: UInt32, _ path: String) { lock.withLock { writing[channel] = (path, Data()) } }
        func append(_ channel: UInt32, _ data: Data) { lock.withLock { writing[channel]?.data.append(data) } }
        func end(_ channel: UInt32) { lock.withLock { if let file = writing.removeValue(forKey: channel) { kept[file.path] = file.data } } }
        private var run: [String] = []
        var commands: [String] { lock.withLock { run } }
        func ran(_ command: String) { lock.withLock { run.append(command) } }
    }
}

/// Windows' screen in a test: a still picture, and what a person did to it.
@MainActor private final class StandInScreen: WindowsScreen {
    private(set) var applied: [SurfaceInput] = []
    func capture() async throws -> DesktopSurfaceConnection.Frame? {
        DesktopSurfaceConnection.Frame(width: 160, height: 120, pixels: [UInt8](repeating: 0x80, count: 160 * 120 * 4), changed: true)
    }
    func apply(_ input: SurfaceInput) async throws { applied.append(input) }
}
