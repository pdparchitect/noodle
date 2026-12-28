// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation

/// A shell a client of the provider opened in a running computer, whatever its kind.
@MainActor public protocol ComputerShell: AnyObject {
    /// Names it to its client, and to the guest where the guest keeps it.
    var id: UUID { get }
    /// Whether it exited, as far as the computer has said.
    var exited: Bool { get }
    /// Output from `offset`, with the offset the next read starts at.
    func read(from offset: Int64) async throws -> ComputerResponse
    /// The output a preview or a live view shows, about the last `bytes` of it.
    func recent(_ bytes: Int) async throws -> ComputerResponse
    func write(_ data: Data) async throws
    func resize(columns: Int, rows: Int) async throws
    /// Whether a command runs in it rather than its shell waiting at the prompt; nil where the computer cannot
    /// tell. A computer that says the shell exited marks it so.
    func runsCommand() async -> Bool?
    func close() async
}

/// A shell whose output the Mac keeps, for reading back from any offset. Neither an SSH server nor the Windows
/// agent says whether a command runs in one.
@MainActor public protocol ReplayedShell: ComputerShell {
    var replay: TerminalReplay { get }
}

extension ReplayedShell {
    public func read(from offset: Int64) async throws -> ComputerResponse { replay.read(from: offset) }
    public func recent(_ bytes: Int) async throws -> ComputerResponse { replay.read(from: max(0, replay.end - Int64(bytes))) }
    public func runsCommand() async -> Bool? { nil }
}

/// A person's own shell in a computer over a stream of its own, as `terminalStream` opens one on either host: what
/// the shell prints goes down the socket in order and whole, a piece once the last has left, and what the person
/// types or resizes comes up it. Ends, closing the shell, when the person leaves or the shell exits or fails.
public enum TerminalStream {
    @MainActor public static func relay(_ shell: any ComputerShell, over socket: SurfaceSocket,
                                        pause: Duration = .milliseconds(30)) async {
        let input = Task { @MainActor in
            for await frame in socket.frames {
                switch TerminalInput(frame) {
                case .keys(let data)?: try? await shell.write(data)
                case .resize(let columns, let rows)? where (1...500).contains(columns) && (1...200).contains(rows):
                    try? await shell.resize(columns: columns, rows: rows)
                default: break
                }
            }
        }
        var offset: Int64 = 0
        while !socket.isClosed {
            // A reader behind gets the shell's output once it catches up, rather than all of it queued here.
            if socket.pending == 0 {
                guard let read = try? await shell.read(from: offset) else { break }
                let data = read.data ?? Data()
                if !data.isEmpty { socket.send(data) }
                offset = read.offset ?? offset
                if data.isEmpty, read.exited == true || shell.exited { break }
                if !data.isEmpty { continue }
            }
            try? await Task.sleep(for: pause)
        }
        input.cancel()
        // What the shell printed last leaves before the stream ends.
        while socket.pending > 0, !socket.isClosed { try? await Task.sleep(for: .milliseconds(10)) }
        socket.close()
        await shell.close()
    }
}
