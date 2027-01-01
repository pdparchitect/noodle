// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import ComputerServiceTesting
import ComputerContainers
import Foundation
import SurfaceWire
@testable import NComputerKit

/// QEMU's place in a test: it installs when told to, and its Windows or macOS is a stand-in agent that echoes a shell
/// and keeps files in memory. `home` is the home its agent says it has.
@MainActor final class StandInAgentHost: AgentHost {
    let home: String
    init(home: String = "C:\\Users\\agent") { self.home = home }
    var supportsPaste = false
    var pasted: [Data] { storage.pasted }
    var problem: String?
    private var installing: CheckedContinuation<Void, Error>?
    var progress: ((String) -> Void)?
    private var running: [URL: (WindowsAgent, StandInGuest)] = [:]
    private(set) var started = 0, stopped = 0
    private let storage = Files()
    var files: [String: Data] { storage.all }
    func put(_ path: String, _ data: Data) { storage.put(path, data) }
    func announce(_ path: String, size: Int) { storage.announce(path, size: size) }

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

    var remainsRunning = false
    func stop(in folder: URL) async {
        guard !remainsRunning else { return }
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
    func screen(in folder: URL) -> (any MachineScreen)? { running[folder] == nil ? nil : screen }

    func disconnectAgent() { running.values.first?.0.disconnected("Restarting") }

    func connectPasteAgent() throws {
        if let (_, guest) = running.values.first { try announcePaste(guest) }
    }

    private func announcePaste(_ guest: StandInGuest) throws {
        let info: [String: Any] = ["agent": "test", "computer": "NOODLE", "user": "agent", "home": home, "canPaste": true]
        guest.send(100, channel: 0, payload: try JSONSerialization.data(withJSONObject: info))
    }

    private func boot(_ folder: URL) async throws -> WindowsAgent {
        let agent = WindowsAgent()
        let storage = storage
        let guest = StandInGuest(agent.guest!) { frame, guest in
            switch frame.type {
            case 25:
                storage.paste(frame.payload)
                guest.send(110, channel: frame.channel, payload: Data("true".utf8))
            case 1:
                let request = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: Any]
                let command = request?["cmd"] as? String ?? ""
                storage.ran(command)
                if command == GuestClipboard.mac || command == GuestClipboard.ubuntu {
                    guard request?["pty"] as? Bool == false else { return }
                    storage.openPipe(frame.channel)
                    guest.send(101, channel: frame.channel, payload: Data("+".utf8))
                    return
                }
                guest.send(102, channel: frame.channel, payload: withUnsafeBytes(of: Int32(0)) { Data($0) })
            case 2:
                if storage.isPipe(frame.channel) { storage.paste(frame.payload) }
                else { guest.send(101, channel: frame.channel, payload: frame.payload) }
            case 4 where storage.isPipe(frame.channel):
                guest.send(102, channel: frame.channel, payload: Data(repeating: 0, count: 4))
            case 12: storage.begin(frame.channel, String(decoding: frame.payload, as: UTF8.self))
            case 14: storage.append(frame.channel, frame.payload)
            case 15: storage.end(frame.channel); guest.send(110, channel: frame.channel, payload: Data("true".utf8))
            case 18:
                let path = String(decoding: frame.payload, as: UTF8.self)
                guard let data = storage.all[path] else { guest.send(111, channel: frame.channel, payload: Data("No such file.".utf8)); return }
                let item = #"{"name":"f","kind":"file","size":\#(storage.announced(path) ?? data.count),"modified":1,"version":"\#(data.count):1"}"#
                guest.send(110, channel: frame.channel, payload: Data(item.utf8))
            case 11:
                let request = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: String]
                guest.send(112, channel: frame.channel, payload: storage.all[request?["path"] ?? ""] ?? Data())
                guest.send(113, channel: frame.channel)
            case 10:
                let folder = String(decoding: frame.payload, as: UTF8.self)
                let items = storage.all.filter { $0.key.split(separator: "\\").dropLast().joined(separator: "\\") == folder }
                    .map { #"{"name":"\#($0.key.split(separator: "\\").last ?? "")","kind":"file","size":\#($0.value.count),"modified":1,"version":"\#($0.value.count):1"}"# }
                guest.send(110, channel: frame.channel, payload: Data("[\(items.joined(separator: ","))]".utf8))
            case 19:
                let request = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: String]
                storage.move(request?["path"] ?? "", to: request?["destination"] ?? "")
                guest.send(110, channel: frame.channel, payload: Data("true".utf8))
            default: break
            }
        }
        if supportsPaste { try announcePaste(guest) } else { guest.hello(home: home) }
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
        func put(_ path: String, _ data: Data) { lock.withLock { kept[path] = data } }
        /// The size the agent says `path` has, when it is not the size it sends.
        private var sizes: [String: Int] = [:]
        func announce(_ path: String, size: Int) { lock.withLock { sizes[path] = size } }
        func announced(_ path: String) -> Int? { lock.withLock { sizes[path] } }
        func move(_ path: String, to destination: String) { lock.withLock { kept[destination] = kept.removeValue(forKey: path) } }
        private var pipes = Set<UInt32>()
        func openPipe(_ id: UInt32) { lock.withLock { _ = pipes.insert(id) } }
        func isPipe(_ id: UInt32) -> Bool { lock.withLock { pipes.contains(id) } }
        private var writes = [Data]()
        var pasted: [Data] { lock.withLock { writes } }
        func paste(_ text: Data) { lock.withLock { writes.append(text) } }
        private var run: [String] = []
        var commands: [String] { lock.withLock { run } }
        func ran(_ command: String) { lock.withLock { run.append(command) } }
    }
}

/// A machine's screen in a test: a still picture of stripes, and what a person did to it.
@MainActor final class StandInScreen: MachineScreen {
    private(set) var shortcuts: [Bool] = []
    func pasteShortcut(command: Bool) async throws { shortcuts.append(command) }
    private(set) var applied: [SurfaceInput] = []
    func capture() async throws -> DesktopSurfaceConnection.Frame? {
        let stripes = (0..<(160 * 120)).flatMap { $0 % 8 < 4 ? [UInt8](repeating: 230, count: 4) : [0, 0, 0, 0] }
        return DesktopSurfaceConnection.Frame(width: 160, height: 120, pixels: stripes, changed: true)
    }
    func apply(_ input: SurfaceInput) async throws { applied.append(input) }
}
