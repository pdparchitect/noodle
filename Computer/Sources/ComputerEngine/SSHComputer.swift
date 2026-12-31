// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerContainers
import ComputerCore
import ComputerService
import Foundation
import NIOCore

/// A computer reached over SSH: one signed-in connection that terminals and files share.
@MainActor public final class SSHComputer {
    let connection: SSHConnection
    public var onEnd: ((ComputerRuntimeEnd) -> Void)?
    private(set) var connected = true
    private var expected = false

    init(connection: SSHConnection) {
        self.connection = connection
        connection.closed.whenComplete { [weak self] _ in
            Task { @MainActor in self?.disconnected() }
        }
    }

    private func disconnected() {
        guard connected else { return }
        connected = false
        if !expected { onEnd?(.disconnected("The connection to the server closed. Start the computer to connect again.")) }
    }

    func close() { expected = true; connection.close() }
}

extension SSHComputer: ComputerRuntime {
    /// Signed in already: starting opens the window's terminal.
    public func start(in session: ComputerSession, store: ComputerStore) async throws {
        defer { session.sshNotice = nil }
        try await openTerminal(in: session, store: store)
        session.showingTerminal = true
    }

    /// A login shell on the server, in place of one that exited.
    public func openTerminal(in session: ComputerSession, store: ComputerStore) async throws {
        session.terminalConnection?.close()
        let terminal = GuestTerminal()
        let shell = SSHTerminalConnection(connection: connection, terminal: terminal)
        try await shell.start()
        guard session.runtime === self else { shell.close(); return }
        session.terminalConnection = shell
        session.terminal = terminal
    }

    public func makeFilesModel(computerID: UUID) -> ComputerFilesModel? {
        ComputerFilesModel(service: SSHFileService(connection: connection), computerID: computerID, workspace: nil)
    }

    public func stop(force: Bool) async throws -> ComputerStopOutcome {
        close()
        return .stopped
    }

    public func cleanUpFailedStart() async -> Bool {
        close()
        return true
    }

    public func openShell() async throws -> any ComputerShell { try await SSHClientShell.open(on: connection) }

    public func transfer(_ direction: ComputerFileTransfer, path: String, staging: URL) async throws -> (path: String, bytes: Int64) {
        let files = SSHFileService(connection: connection)
        defer { Task { await files.close() } }
        return try await direction.run(path: path, staging: staging, home: { try await files.homeDirectory() },
                                       upload: { try await files.upload($0, to: $1, progress: { _ in }) },
                                       download: { try await files.download($0, to: $1) })
    }
}

struct SSHKindBehavior: ComputerKindBehavior {
    let capabilities = ComputerKindCapabilities(terminalAndFiles: true)
    /// There is no screen, so a live view shows a shell, as for a shell container.
    let clientService: ComputerClientService? = ComputerClientService()

    /// Signs in, trusting the server's key at its first sign-in.
    @MainActor func makeRuntime(for session: ComputerSession, in store: ComputerStore) async throws -> any ComputerRuntime {
        guard var destination = session.computer.ssh else { throw ComputerError("This computer has no address.") }
        if let previous = session.runtime as? SSHComputer { previous.close(); session.runtime = nil }
        session.sshNotice = nil
        do {
            let secret = destination.credential == nil ? nil : try store.sshSecrets.load(session.id)
            if destination.credential != nil, secret == nil {
                throw ComputerError("The Keychain no longer has this computer's key or password. Delete the computer and add it again.")
            }
            let connection = try await SSHConnection.connect(to: destination, secret: secret) { [weak session] text in
                Task { @MainActor in session?.sshNotice = text }
            }
            if destination.hostKey == nil {
                destination.hostKey = connection.hostKey
                var computer = session.computer
                computer.ssh = destination
                do { session.computer = try store.library.save(computer) } catch { connection.close(); throw error }
            }
            return SSHComputer(connection: connection)
        } catch {
            session.sshNotice = nil
            throw error
        }
    }

    func deletion(of computer: Computer) -> (title: String, action: String, message: String) {
        ("Delete \(computer.name)?", "Delete", "Its key or password is removed from this Mac. Nothing changes on the server.")
    }

    func idleMessage(for computer: Computer, phase: ComputerPhase) -> String {
        phase.busy ? "Connecting…" : "Start this computer to connect."
    }
}

/// The terminal shown in the window: a login shell on the server.
@MainActor public final class SSHTerminalConnection: ComputerTerminalConnection {
    let terminal: GuestTerminal
    private let connection: SSHConnection
    private var channel: Channel?
    private var input: Task<Void, Never>?
    /// The shell exited; opening Terminal again starts a new one.
    private(set) var ended = false

    init(connection: SSHConnection, terminal: GuestTerminal) { self.connection = connection; self.terminal = terminal }

    func start() async throws {
        let io = terminal.io
        let screen = terminal.view.getTerminal()
        let channel = try await SSHShell.open(on: connection, columns: screen.cols, rows: screen.rows, output: { data in
            try? io.write(data)
        }, exited: { [weak self] in
            try? io.write(Data("\r\n[Shell exited. Press Return to open a new shell.]\r\n".utf8))
            Task { @MainActor in self?.shellExited() }
        })
        ended = false
        self.channel = channel
        terminal.resize = { columns, rows in SSHShell.resize(channel, columns: columns, rows: rows) }
        input = Task { for await data in io.stream() { SSHShell.write(data, to: channel) } }
    }

    private func shellExited() {
        guard channel != nil else { return }
        ended = true
        input?.cancel()
        terminal.retryConnection = { [weak self] in
            guard let self else { return }
            self.terminal.retryConnection = nil
            self.terminal.reconnect()
            Task {
                do { try await self.start() }
                catch {
                    try? self.terminal.io.write(Data("\r\nCould not open a shell: \(error.localizedDescription)\r\n".utf8))
                    self.shellExited()
                }
            }
        }
    }

    func close() {
        input?.cancel()
        terminal.retryConnection = nil
        channel?.close(promise: nil)
        channel = nil
        terminal.io.finish()
    }
}

/// The server's files over SFTP, for the same browser, preview, import, export and drag workflows the other computers use.
actor SSHFileService: ComputerFileService {
    private let connection: SSHConnection
    private var client: SFTPClient?

    init(connection: SSHConnection) { self.connection = connection }

    private func sftp() async throws -> SFTPClient {
        if let client, client.isOpen { return client }
        let opened = try await SFTPClient.open(on: connection)
        client = opened
        return opened
    }

    func close() { client?.close(); client = nil }

    func homeDirectory() async throws -> String {
        try GuestFile.normalize(try await sftp().realpath("."))
    }

    func list(_ path: String) async throws -> [GuestFile] {
        try await SFTPFiles.list(path, over: sftp()).map {
            GuestFile(name: $0.name, kind: $0.kind, size: $0.size, modified: $0.modified, version: $0.version)
        }
    }

    private func file(at path: String) async throws -> GuestFile {
        let attributes = try await sftp().lstat(path)
        let name = (path as NSString).lastPathComponent
        return GuestFile(name: name.isEmpty ? "/" : name, kind: attributes.kind, size: Int64(clamping: attributes.size ?? 0),
                         modified: Int64(attributes.modified ?? 0), version: attributes.version)
    }

    func read(_ file: GuestFile, path: String, to destination: URL, preview: Bool,
              progress: @escaping @Sendable (Int64) -> Void) async throws {
        let limit = preview ? PreviewPolicy.fileLimit : FileImportPlan.fileLimit
        guard file.regular, file.size >= 0, file.size <= limit else {
            throw ComputerError(preview ? "This file is too large to preview." : "Only regular files up to 8 GB can be exported.")
        }
        let sftp = try await sftp()
        let handle = try await sftp.openFile(path, .read)
        defer { Task { try? await sftp.closeHandle(handle) } }
        let current = try await sftp.fstat(handle)
        guard current.kind == "file", current.version == file.version else { throw ComputerError("The file changed; refresh and try again.") }
        let output = try FileOutput(limit: file.size, url: destination, progress: progress)
        do {
            try await withTaskCancellationHandler {
                try await sftp.download(handle, size: UInt64(file.size)) { try output.write($0) }
            } onCancel: { output.cancel() }
            _ = try output.finish(expected: file.size)
        } catch { output.cancel(); throw error }
    }

    func download(_ path: String, to destination: URL) async throws -> Int64 {
        let file = try await file(at: path)
        try await read(file, path: path, to: destination, preview: false)
        return file.size
    }

    func upload(_ source: URL, to path: String, progress: @escaping @Sendable (Int64) async -> Void) async throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size <= FileImportPlan.fileLimit else {
            throw ComputerError("Choose a regular file up to 8 GB.")
        }
        let input = try FileInput(url: source, limit: Int64(size), progress: progress)
        let sftp = try await sftp()
        try await SFTPFiles.publish(to: path, over: sftp) { handle in
            let written = try await withTaskCancellationHandler {
                try await sftp.upload(handle, from: input.stream())
            } onCancel: { input.cancel() }
            guard written == UInt64(size) else { throw ComputerError("The file changed or the transfer was incomplete.") }
        }
    }

    func createImportDirectory(_ path: String) async throws { try await sftp().mkdir(path) }

    func change(_ operation: String, path: String, extra: [String]) async throws {
        switch operation {
        case "rename":
            guard let destination = extra.first else { throw ComputerError("Missing destination.") }
            try await SFTPFiles.change(operation, path: path, destination: GuestFile.normalize(destination), over: sftp())
        case "copy":
            guard extra.count == 2 else { throw ComputerError("Missing file version or destination.") }
            try await SFTPFiles.change(operation, path: path, destination: GuestFile.normalize(extra[1]), version: extra[0], over: sftp())
        default:
            try await SFTPFiles.change(operation, path: path, over: sftp())
        }
    }
}
