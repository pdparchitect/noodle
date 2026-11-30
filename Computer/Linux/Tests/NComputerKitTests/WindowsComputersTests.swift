import ComputerBridge
import ComputerCore
import ComputerService
import ComputerServiceTesting
import Foundation
import XCTest
@testable import NComputerKit

/// Windows as ncomputerd's clients see it: offered where this machine can run it, made for whoever asks, installed
/// in the background, and used through the SSH its installation turns on. A stand-in host takes QEMU's place.
@MainActor final class WindowsComputersTests: XCTestCase {
    private var data: URL!
    private var server: EchoSSHServer!
    private let peer = "uid:1000"

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("ncomputerd-\(UUID().uuidString)")
        server = try await EchoSSHServer.start()
    }

    override func tearDown() async throws {
        try? await server?.channel.close()
        try? FileManager.default.removeItem(at: data)
    }

    private func create(_ computers: LinuxComputers, name: String = "Build box") async throws -> RemoteComputer {
        var request = ComputerRequest(.create)
        request.computer = ComputerDraft(template: "windows", name: name, description: "Visual Studio", symbol: "pc", colour: 1)
        let made = try await computers.handle(request, peer: peer).computers?.first
        return try XCTUnwrap(made)
    }

    func testWindowsIsOfferedOnlyWhereItCanRunAndOtherwiseItSaysWhy() async throws {
        let computers = try LinuxComputers(data: data, windows: StandInWindows(port: server.port))
        let templates = try await computers.handle(ComputerRequest(.templates), peer: peer).templates
        XCTAssertEqual(templates?.map(\.id), ["windows"])
        XCTAssertEqual(templates?.first?.name, "Windows")

        let unable = StandInWindows(port: server.port)
        unable.problem = "This machine has no KVM."
        let elsewhere = try LinuxComputers(data: data, windows: unable)
        do {
            _ = try await elsewhere.handle(ComputerRequest(.templates), peer: peer)
            XCTFail("Offered Windows where it cannot run")
        } catch { XCTAssertEqual(error.localizedDescription, "This machine has no KVM.") }
    }

    func testAWindowsComputerInstallsInTheBackgroundAndThenBotsUseIt() async throws {
        let host = StandInWindows(port: server.port)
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
        let password = computers.library.directory(for: made.id).appendingPathComponent("password")
        XCTAssertEqual(try String(contentsOf: password, encoding: .utf8), host.password, "Kept for Remote Desktop")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: password.path)[.posixPermissions] as? Int), 0o600)
        host.progress?("Installing Windows")
        let doing = try await computers.handle(ComputerRequest(.list), peer: peer).computers?.first?.state
        XCTAssertEqual(doing, "Installing Windows")

        // Installed, it is running, and a bot's terminal is PowerShell over its SSH.
        host.finish()
        try await waitUntil { try await computers.handle(ComputerRequest(.list), peer: self.peer).computers?.first?.state == "Running" }
        XCTAssertEqual(try computers.library.load().first?.installationComplete, true)
        XCTAssertNotNil(try computers.library.load().first?.ssh?.hostKey, "Its key is trusted from the installation on")
        // Its bots are told, once, through the Hub's next look at notices.
        let told = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(told, [ComputerIdleNotice(computerID: made.id, agentID: nil,
                                                 note: "Build box finished installing Windows and is running. You can use it now.", assigned: true)])
        let again = try await computers.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(again, [])
        _ = try await computers.handle(start, peer: peer)
        var open = start
        open.operation = .terminalOpen
        let terminal = try await computers.handle(open, peer: peer).terminalID
        XCTAssertNotNil(terminal)

        // Stopping shuts Windows down.
        var stop = start
        stop.operation = .stop
        let stopped = try await computers.handle(stop, peer: peer).computers?.first?.state
        XCTAssertEqual(stopped, "Stopped")
        XCTAssertEqual(host.stopped, 1)
        _ = try await computers.handle(start, peer: peer)
        XCTAssertEqual(host.started, 1)
    }

    func testAnInstallationThatFailsSaysWhy() async throws {
        let host = StandInWindows(port: server.port)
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
        let computers = try LinuxComputers(data: data, windows: StandInWindows(port: server.port))
        let made = try await create(computers)
        let restarted = try LinuxComputers(data: data, windows: StandInWindows(port: server.port))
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

        let again = try LinuxComputers(data: data, windows: StandInWindows(port: server.port))
        let later = try await again.handle(ComputerRequest(.idle), peer: peer).idle
        XCTAssertEqual(later, [], "Told once")
        do {
            _ = try await again.handle(start, peer: peer)
            XCTFail("Started after another restart")
        } catch { XCTAssertTrue(error.localizedDescription.contains("ncomputerd stopped while it installed"), "The reason is kept") }
    }

    func testItsMakerDeletesItWithEverythingItKept() async throws {
        let host = StandInWindows(port: server.port)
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

/// QEMU's place in a test: it installs when told to, and its Windows answers SSH on the test server's port.
@MainActor private final class StandInWindows: WindowsHost {
    var problem: String?
    let port: Int
    private var installing: CheckedContinuation<Void, Error>?
    var progress: ((String) -> Void)?
    private var running = Set<URL>()
    private(set) var started = 0, stopped = 0
    private(set) var password: String?

    init(port: Int) { self.port = port }

    func unavailable() -> String? { problem }

    func install(_ computer: Computer, in folder: URL, key: SSHKey, password: String, progress: @escaping @MainActor (String) -> Void) async throws -> Int {
        self.progress = progress
        self.password = password
        try await withCheckedThrowingContinuation { installing = $0 }
        running.insert(folder)
        return port
    }

    var isInstalling: Bool { installing != nil }
    func finish() { installing?.resume(); installing = nil }
    func fail(_ message: String) { installing?.resume(throwing: ComputerError(message)); installing = nil }

    func start(_ computer: Computer, in folder: URL) async throws -> Int {
        started += 1
        running.insert(folder)
        return port
    }

    func sshPort(in folder: URL) -> Int? { running.contains(folder) ? port : nil }

    func stop(in folder: URL) async {
        if running.remove(folder) != nil { stopped += 1 }
    }
}
