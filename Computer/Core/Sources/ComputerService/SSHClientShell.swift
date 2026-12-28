// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
import NIOCore

/// A client's shell on the server, its own SSH channel, with its output kept for reading back.
@MainActor public final class SSHClientShell: ReplayedShell {
    public let id = UUID()
    public var replay = TerminalReplay()
    public private(set) var exited = false
    private var channel: Channel?

    private init() {}

    public static func open(on connection: SSHConnection) async throws -> SSHClientShell {
        let shell = SSHClientShell()
        shell.channel = try await SSHShell.open(on: connection, columns: 120, rows: 30, output: { [weak shell] data in
            Task { @MainActor in shell?.replay.append(data) }
        }, exited: { [weak shell] in
            Task { @MainActor in shell?.exited = true }
        })
        return shell
    }

    public func write(_ data: Data) async throws { if let channel { SSHShell.write(data, to: channel) } }
    public func resize(columns: Int, rows: Int) async throws { if let channel { SSHShell.resize(channel, columns: columns, rows: rows) } }
    public func close() async { exited = true; channel?.close(promise: nil); channel = nil }
}
