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
