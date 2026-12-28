// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import ComputerService
import Containerization
import Foundation

/// Only transports bytes to a guest PTY. Never launches a shell on the host.
public final class GuestTerminalIO: ReaderStream, Writer, @unchecked Sendable {
    private let input = AsyncStream<Data>.makeStream()
    private let output = AsyncStream<Data>.makeStream()
    public init() {}
    public func stream() -> AsyncStream<Data> { input.stream }
    public var received: AsyncStream<Data> { output.stream }
    public func send(_ data: Data) { input.continuation.yield(data) }
    public func write(_ data: Data) throws { output.continuation.yield(data) }
    public func close() throws { output.continuation.finish() }
    public func finish() { input.continuation.finish(); output.continuation.finish() }
}

/// The processes clients run in a Linux computer's workspace, as the computer's own user, by Noodle Computer on the
/// Mac and ncomputerd on Linux alike.
public enum ContainerProcesses {
    /// A client's shell: its own PTY, separate from the app's terminal, sharing the computer's files.
    public static func terminal(in pod: LinuxPod, guest: LinuxProcessConfiguration, io: GuestTerminalIO, id: UUID) async throws -> LinuxProcess {
        let process = try await pod.execInContainer("workspace", processID: "noodle-\(id.uuidString.lowercased())") { config in
            config.arguments = ["/bin/sh", "-c", GuestShell.command]
            config.user = guest.user
            config.environmentVariables = GuestShell.environment(inheriting: guest.environmentVariables) + [GuestShell.terminalVariable + "=" + id.uuidString.lowercased()]
            config.terminal = true; config.stdin = io; config.stdout = io
        }
        do {
            try await process.start()
            try await process.resize(to: .init(width: 100, height: 30))
            return process
        } catch {
            try? await process.kill(.kill); try? await process.delete(); io.finish()
            throw error
        }
    }

    /// An independent, non-PTY binary channel. The guest's paths are argv values.
    public static func file(in pod: LinuxPod, guest: LinuxProcessConfiguration, arguments: [String], input: (any ReaderStream)? = nil,
                            output: any Writer, errors: any Writer) async throws -> LinuxProcess {
        try await pod.execInContainer("workspace", processID: "files-\(UUID().uuidString)") { config in
            config.arguments = arguments
            config.user = guest.user
            config.environmentVariables = GuestShell.environment(inheriting: guest.environmentVariables, terminal: false)
            config.stdin = input
            config.stdout = output
            config.stderr = errors
        }
    }

    /// Whether a command runs in the foreground of client terminal `id`, rather than its shell waiting at the
    /// prompt; nil when the guest cannot tell.
    public static func runsCommand(in pod: LinuxPod, guest: LinuxProcessConfiguration, terminal id: UUID) async -> Bool? {
        let output = ComputerOutput()
        guard let process = try? await file(in: pod, guest: guest,
                                            arguments: ["/bin/sh", "-c", GuestShell.foregroundCheck, "sh", id.uuidString.lowercased(), "/proc"],
                                            output: output, errors: ComputerOutput()) else { return nil }
        do {
            try await process.start()
            _ = try await process.wait(timeoutInSeconds: 10)
            try? await process.delete()
        } catch {
            try? await process.kill(.kill); try? await process.delete()
            return nil
        }
        return GuestShell.runsCommand(output.text())
    }
}

/// A client's shell in a Linux computer, with what it printed kept for clients to read.
@MainActor public final class ContainerShell: ReplayedShell {
    public let id: UUID
    private let io: GuestTerminalIO
    private let process: LinuxProcess
    private let foreground: @MainActor () async -> Bool?
    public var replay = TerminalReplay()
    public private(set) var exited = false
    private var outputTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?

    /// `foreground` says whether a command runs in it.
    public init(id: UUID, io: GuestTerminalIO, process: LinuxProcess, foreground: @escaping @MainActor () async -> Bool?) {
        self.id = id; self.io = io; self.process = process; self.foreground = foreground
        outputTask = Task { [weak self] in
            for await data in io.received { self?.replay.append(data) }
        }
        exitTask = Task { [weak self] in
            _ = try? await process.wait()
            self?.exited = true
            try? await process.delete()
            io.finish()
        }
    }

    public func write(_ data: Data) async throws { io.send(data) }

    public func resize(columns: Int, rows: Int) async throws {
        try await process.resize(to: .init(width: UInt16(clamping: columns), height: UInt16(clamping: rows)))
    }

    public func runsCommand() async -> Bool? { await foreground() }

    public func close() async {
        exited = true
        try? await process.kill(.kill)
        try? await process.delete()
        io.finish(); outputTask?.cancel(); exitTask?.cancel()
    }

    deinit { outputTask?.cancel(); exitTask?.cancel(); io.finish() }
}
