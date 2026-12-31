// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import ComputerBridge
import Foundation
import HubCompanions
import HubCore
import HubLink
import NoodleCore
import XCTest

/// A person browsing one of their computers' files from a device, through the Hub: listed, changed, and files moved
/// both ways in the link's pieces, staged where bots' transfers are; nobody else's computer is reachable.
@MainActor final class ComputerFileBrowsingTests: XCTestCase {
    private final class Provider: @unchecked Sendable {
        let lock = NSLock()
        let staging: URL
        let box = RemoteComputer(id: UUID(), name: "Build box", kind: "Shell", state: "Running", symbol: "terminal")
        var files: [String: Data] = ["/home/agent/big.bin": Data((0..<1_200_000).map { UInt8($0 % 251) })]
        var changes: [String] = []
        var owner: ComputerOwner?
        init(staging: URL) { self.staging = staging }

        func answer(_ request: ComputerRequest) throws -> ComputerResponse {
            try lock.withLock {
                var response = ComputerResponse()
                response.capabilities = ComputerCapabilities()
                switch request.operation {
                case .list:
                    var box = box
                    box.owner = owner
                    response.computers = [box]
                case .setOwner: owner = request.owner
                case .fileList:
                    response.path = request.path == "~" ? "/home/agent" : request.path
                    response.files = files.map { RemoteFile(name: ($0.key as NSString).lastPathComponent, kind: "file", size: Int64($0.value.count), modified: 60, version: "v1") }
                        .sorted { $0.name < $1.name }
                case .fileChange: changes.append([request.change, request.path, request.destination, request.fileVersion].compactMap { $0 }.joined(separator: " "))
                case .fileDownload:
                    let data = try XCTUnwrap(files[request.path!])
                    try data.write(to: try ComputerTransferFiles.staging(root: staging, id: request.transferID!, create: false))
                    response.byteCount = Int64(data.count)
                case .fileUpload:
                    let data = try Data(contentsOf: try ComputerTransferFiles.staging(root: staging, id: request.transferID!, create: false))
                    files[request.path!] = data
                    response.byteCount = Int64(data.count)
                default: break
                }
                return response
            }
        }
    }

    func testAPersonBrowsesTheirComputersFilesFromADevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("browsing-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("Computer transfers")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada"), bob = try access.addUser(named: "Bob")
        let provider = Provider(staging: staging)
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { staging }, call: { try provider.answer($0) },
                                     openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        let box = try await computers.lend("Build box", to: ada).id

        let home = try await computers.files(LinkComputerFiles(computerID: box, path: "~"), for: ada)
        XCTAssertEqual(home.path, "/home/agent")
        XCTAssertEqual(home.files, [LinkComputerFile(name: "big.bin", kind: "file", size: 1_200_000, modified: Date(timeIntervalSince1970: 60), version: "v1")])

        try await computers.change(LinkComputerFileChange(computerID: box, path: "/home/agent/big.bin", change: "copy",
                                                          destination: "/home/agent/copy.bin", version: "v1"), for: ada)
        XCTAssertEqual(provider.changes, ["copy /home/agent/big.bin /home/agent/copy.bin v1"])

        // Down in the link's pieces, then up again under another name.
        var downloaded = Data(), total = 0
        repeat {
            let reply = try await computers.download(LinkComputerFileFetch(computerID: box, path: "/home/agent/big.bin", offset: downloaded.count), for: ada)
            guard case .chunk(let data, let count) = reply, !data.isEmpty else { return XCTFail("Expected a nonempty download chunk") }
            downloaded.append(data)
            total = count
        } while downloaded.count < total
        XCTAssertEqual(downloaded, provider.files["/home/agent/big.bin"])
        let late = try? await computers.download(LinkComputerFileFetch(computerID: box, path: "/home/agent/big.bin", offset: 512), for: ada)
        XCTAssertNil(late, "Sent in full, it is not kept")

        var offset = 0
        while offset < downloaded.count {
            let data = downloaded.subdata(in: offset..<min(offset + LinkProtocol.chunkSize, downloaded.count))
            let reply = try await computers.upload(LinkComputerFilePiece(computerID: box, path: "/home/agent/up.bin", size: Int64(downloaded.count),
                                                                         offset: Int64(offset), data: data), for: ada)
            guard case .done = reply else { return XCTFail("Expected the upload piece to be accepted") }
            offset += data.count
        }
        XCTAssertEqual(provider.files["/home/agent/up.bin"], downloaded)
        let left = try FileManager.default.contentsOfDirectory(atPath: staging.appendingPathComponent("file-transfers").path)
        XCTAssertEqual(left, [], "Nothing stays staged")

        let skipped = try? await computers.upload(LinkComputerFilePiece(computerID: box, path: "/home/agent/gap.bin", size: 10, offset: 4,
                                                                        data: Data(count: 2)), for: ada)
        XCTAssertNil(skipped, "Pieces come in order")
        let bobs = try? await computers.files(LinkComputerFiles(computerID: box, path: "~"), for: bob)
        XCTAssertNil(bobs, "Ada's computer is not Bob's to browse")
    }

    /// The device's end of a stream, as the Hub relays to it.
    private final class DeviceStream: LinkServerStream, @unchecked Sendable {
        let peer = LinkIdentity().publicKey
        private let lock = NSLock()
        private var handler: (@Sendable (Data) -> Void)?
        private var closedHandlers: [@Sendable () -> Void] = []
        private(set) var received = Data()
        private(set) var isClosed = false
        var pendingBytes: Int { 0 }
        func onFrame(_ handler: @escaping @Sendable (Data) -> Void) { lock.withLock { self.handler = handler } }
        func onClose(_ handler: @escaping @Sendable () -> Void) { lock.withLock { closedHandlers.append(handler) } }
        func send(_ payload: Data) { lock.withLock { received.append(payload) } }
        func close() { let handlers = lock.withLock { isClosed = true; return closedHandlers }; handlers.forEach { $0() } }
        func type(_ input: TerminalInput) { lock.withLock { handler }?(input.encoded) }
        var text: String { lock.withLock { String(decoding: received, as: UTF8.self) } }
    }

    func testAPersonOpensTheirComputersTerminalFromADevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada"), bob = try access.addUser(named: "Bob")
        let provider = Provider(staging: root)
        let asked = NSLock()
        nonisolated(unsafe) var requests: [ComputerRequest] = []
        nonisolated(unsafe) var shells: [SurfaceSocket] = []
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { try provider.answer($0) },
                                     openSurface: { request in
            // The computer's side: a shell that echoes what is typed.
            var fds: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds) == 0 else { throw ComputerBridgeError("No socket.") }
            let shell = SurfaceSocket(fd: fds[1])
            asked.withLock { requests.append(request); shells.append(shell) }
            Task { for await frame in shell.frames { if case .keys(let data)? = TerminalInput(frame) { shell.send(data) } } }
            return SurfaceSocket(fd: fds[0])
        })
        let box = try await computers.lend("Build box", to: ada).id

        let device = DeviceStream()
        try await computers.terminal(LinkComputerTerminal(computerID: box, columns: 100, rows: 30), for: ada).relay(to: device)
        let request = try XCTUnwrap(asked.withLock { requests.first })
        XCTAssertEqual(request.operation, .terminalStream)
        XCTAssertEqual(request.computerID, box)
        XCTAssertEqual([request.columns, request.rows], [100, 30])
        XCTAssertNil(request.agentID, "The person's own, not a bot's")
        device.type(.keys(Data("ls\n".utf8)))
        for _ in 0..<200 where device.text != "ls\n" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(device.text, "ls\n")

        asked.withLock { shells.first }?.close()
        for _ in 0..<200 where !device.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(device.isClosed, "The shell's end ends the device's stream")
        let bobs = try? await computers.terminal(LinkComputerTerminal(computerID: box, columns: 80, rows: 24), for: bob)
        XCTAssertNil(bobs, "Ada's computer is not Bob's to open")
    }
}
#endif
