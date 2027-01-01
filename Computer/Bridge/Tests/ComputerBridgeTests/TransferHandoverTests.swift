// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Glibc
import XCTest
@testable import ComputerBridge

/// Linux's client and provider may be separate accounts, as noodled and ncomputerd are on a server, each with its
/// own private staging folder neither can open. The client hands the open file over on the request's connection,
/// and the provider finds it in its own folder, as when both share one.
final class TransferHandoverTests: XCTestCase {
    private var folder: URL!
    private var client: URL { folder.appendingPathComponent("client") }
    private var provider: URL { folder.appendingPathComponent("provider") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for place in [client, provider] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// A provider that keeps uploads as its own staging folder had them, and downloads `downloaded`.
    private func serve(keeping uploads: Mutex) throws -> (URL, ComputerConnectionServer) {
        let url = folder.appendingPathComponent("c.sock")
        let provider = provider
        let server = try ComputerConnectionServer(socket: url, transfers: provider,
                                                  authenticate: { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }) { request, _ in
            do {
                let payload = try ComputerTransferFiles.staging(root: provider, id: request.transferID!, create: false)
                var response = ComputerResponse()
                if request.operation == .fileUpload {
                    let data = try Data(contentsOf: payload)
                    uploads.set(data)
                    response.byteCount = Int64(data.count)
                } else {
                    try Data("downloaded".utf8).write(to: payload)
                    response.byteCount = 10
                }
                return response
            } catch { return ComputerResponse(error: error.localizedDescription) }
        }
        return (url, server)
    }

    private func request(_ operation: ComputerOperation, _ id: UUID) -> ComputerRequest {
        var request = ComputerRequest(operation, computerID: UUID())
        request.transferID = id
        request.path = "/home/agent/file"
        return request
    }

    private let authenticate: @Sendable (Int32) throws -> String = { try ComputerConnection.authenticatePeer($0, users: [getuid()]) }

    func testCancellingTheCallerStopsTheProvidersCopy() async throws {
        let url = folder.appendingPathComponent("cancel.sock")
        let started = expectation(description: "copy started")
        let cancelled = expectation(description: "provider cancelled")
        let server = try ComputerConnectionServer(socket: url, transfers: provider, authenticate: authenticate) { _, _ in
            started.fulfill()
            do { try await Task.sleep(for: .seconds(4)) }
            catch { cancelled.fulfill() }
            return ComputerResponse(error: "Stopped")
        }
        defer { withExtendedLifetime(server) {} }
        let id = UUID()
        try Data("file".utf8).write(to: try ComputerTransferFiles.staging(root: client, id: id, create: true))
        let call = Task { try await ComputerConnection.call(request(.fileUpload, id), socket: url, staging: client, authenticate: authenticate) }
        await fulfillment(of: [started], timeout: 2)
        call.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        _ = await call.result
    }

    func testProviderSharesTheUploadExtentsWhereCloningIsSupported() async throws {
        let id = UUID()
        let source = try ComputerTransferFiles.staging(root: client, id: id, create: true)
        try Data(repeating: 7, count: 64 * 1024).write(to: source)
        let input = try ComputerTransferFiles.openSource(source)
        defer { close(input) }
        let probe = provider.appendingPathComponent("probe")
        let fd = open(probe.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        guard ioctl(fd, 0x4004_9409, input) == 0 else { throw XCTSkip("This filesystem cannot clone files.") }
        try FileManager.default.removeItem(at: probe)
        let provider = provider
        let url = folder.appendingPathComponent("clone.sock")
        let server = try ComputerConnectionServer(socket: url, transfers: provider, authenticate: authenticate) { _, _ in
            do {
                let staged = try ComputerTransferFiles.staging(root: provider, id: id, create: false)
                let file = try ComputerTransferFiles.openSource(staged)
                defer { close(file) }
                // FS_IOC_FIEMAP: one extent after the 32-byte header, with FIEMAP_FLAG_SYNC.
                var map = [UInt32](repeating: 0, count: 22)
                map[2] = 64 * 1024
                map[4] = 1
                map[6] = 1
                let status = map.withUnsafeMutableBytes { ioctl(file, 0xc020_660b, $0.baseAddress!) }
                XCTAssertEqual(status, 0)
                XCTAssertEqual(map[5], 1)
                XCTAssertNotEqual(map[18] & 0x2000, 0, "FIEMAP_EXTENT_SHARED")
                return ComputerResponse()
            } catch { return ComputerResponse(error: error.localizedDescription) }
        }
        defer { withExtendedLifetime(server) {} }
        _ = try await ComputerConnection.call(request(.fileUpload, id), socket: url, staging: client, authenticate: authenticate)
    }

    func testAnUploadReachesTheProvidersOwnFolder() async throws {
        let uploads = Mutex()
        let (url, server) = try serve(keeping: uploads)
        let id = UUID()
        try Data("uploaded".utf8).write(to: try ComputerTransferFiles.staging(root: client, id: id, create: true))
        let response = try await ComputerConnection.call(request(.fileUpload, id), socket: url, staging: client, authenticate: authenticate)
        XCTAssertEqual(response.byteCount, 8)
        XCTAssertEqual(uploads.value, Data("uploaded".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: provider.appendingPathComponent("file-transfers").path), [],
                       "The provider's copy is gone once answered")
        withExtendedLifetime(server) {}
    }

    func testADownloadComesBackIntoTheClientsFile() async throws {
        let (url, server) = try serve(keeping: Mutex())
        let id = UUID()
        let payload = try ComputerTransferFiles.staging(root: client, id: id, create: true)
        let response = try await ComputerConnection.call(request(.fileDownload, id), socket: url, staging: client, authenticate: authenticate)
        XCTAssertEqual(response.byteCount, 10)
        XCTAssertEqual(try Data(contentsOf: payload), Data("downloaded".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: provider.appendingPathComponent("file-transfers").path), [])
        withExtendedLifetime(server) {}
    }

    func testAFailedDownloadLeavesNoStagedCopyOnTheProvider() async throws {
        let id = UUID()
        let payload = try ComputerTransferFiles.staging(root: client, id: id, create: true)
        let request = self.request(.fileDownload, id)
        let fd = try XCTUnwrap(ComputerConnection.handover(for: request, staging: client))
        let result = await ComputerConnection.answer(request, file: fd, transfers: provider) {
            do {
                let partial = try ComputerTransferFiles.staging(root: self.provider, id: id, create: false)
                try Data("part".utf8).write(to: partial)
                return ComputerResponse(error: "Interrupted")
            } catch { return ComputerResponse(error: error.localizedDescription) }
        }
        XCTAssertEqual(result.error, "Interrupted")
        XCTAssertEqual(try Data(contentsOf: payload), Data())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: provider.appendingPathComponent("file-transfers").path), [])
    }

    /// Without a file handed over, a provider answers from its own folder as before, where both share one.
    func testATransferWithoutAHandoverUsesTheSharedFolder() async throws {
        let uploads = Mutex()
        let (url, server) = try serve(keeping: uploads)
        let id = UUID()
        try Data("shared".utf8).write(to: try ComputerTransferFiles.staging(root: provider, id: id, create: true))
        _ = try await ComputerConnection.call(request(.fileUpload, id), socket: url, authenticate: authenticate)
        XCTAssertEqual(uploads.value, Data("shared".utf8))
        withExtendedLifetime(server) {}
    }
}

private final class Mutex: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    var value: Data? { lock.lock(); defer { lock.unlock() }; return data }
}
#endif
