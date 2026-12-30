// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Glibc
import XCTest
@testable import BrowserBridge

/// On a server noodled and nbrowserd are separate accounts, each with its own private staging folder neither can open.
/// noodled hands the open file over on the request's connection, and nbrowserd finds it in its own folder, as when
/// both share one.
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

    /// A provider that keeps uploads as its own staging folder had them, and pictures a page as `picture`.
    private func serve(keeping uploads: Kept) throws -> (URL, BrowserConnectionServer) {
        let url = folder.appendingPathComponent("b.sock")
        let provider = provider
        let server = try BrowserConnectionServer(socket: url, transfers: provider, authenticate: { try BrowserConnection.authenticatePeer($0, users: [getuid()]) }) { request, _ in
            do {
                let payload = try BrowserTransferFiles.staging(root: provider, id: request.transferID!, create: false)
                var response = BrowserResponse()
                if request.operation == .upload {
                    let data = try Data(contentsOf: payload)
                    uploads.set(data)
                    response.byteCount = Int64(data.count)
                } else {
                    try Data("picture".utf8).write(to: payload)
                    response.byteCount = 7
                }
                return response
            } catch { return BrowserResponse(error: error.localizedDescription) }
        }
        return (url, server)
    }

    private func request(_ operation: BrowserOperation, _ id: UUID) -> BrowserRequest {
        var request = BrowserRequest(operation, browserID: UUID(), tabID: UUID())
        request.transferID = id
        request.target = "input[type=file]"
        return request
    }

    private let authenticate: @Sendable (Int32) throws -> String = { try BrowserConnection.authenticatePeer($0, users: [getuid()]) }

    func testAnUploadReachesTheProvidersOwnFolder() async throws {
        let uploads = Kept()
        let (url, server) = try serve(keeping: uploads)
        let id = UUID()
        try Data("uploaded".utf8).write(to: try BrowserTransferFiles.staging(root: client, id: id, create: true))
        let response = try await BrowserConnection.call(request(.upload, id), socket: url, staging: client, authenticate: authenticate)
        XCTAssertNil(response.error)
        XCTAssertEqual(uploads.value, Data("uploaded".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: provider.appendingPathComponent("file-transfers").path), [],
                       "The provider's copy is gone once answered")
        withExtendedLifetime(server) {}
    }

    func testAScreenshotComesBackIntoTheClientsFile() async throws {
        let (url, server) = try serve(keeping: Kept())
        let id = UUID()
        let payload = try BrowserTransferFiles.staging(root: client, id: id, create: true)
        let response = try await BrowserConnection.call(request(.screenshot, id), socket: url, staging: client, authenticate: authenticate)
        XCTAssertNil(response.error)
        XCTAssertEqual(try Data(contentsOf: payload), Data("picture".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: provider.appendingPathComponent("file-transfers").path), [])
        withExtendedLifetime(server) {}
    }

    /// Without a file handed over, a provider answers from its own folder, where both share one, as on the Mac.
    func testATransferWithoutAHandoverUsesTheSharedFolder() async throws {
        let uploads = Kept()
        let (url, server) = try serve(keeping: uploads)
        let id = UUID()
        try Data("shared".utf8).write(to: try BrowserTransferFiles.staging(root: provider, id: id, create: true))
        _ = try await BrowserConnection.call(request(.upload, id), socket: url, authenticate: authenticate)
        XCTAssertEqual(uploads.value, Data("shared".utf8))
        withExtendedLifetime(server) {}
    }
}

private final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    var value: Data? { lock.lock(); defer { lock.unlock() }; return data }
}
#endif
