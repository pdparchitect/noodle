// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import Foundation
@testable import HubCompanions
@testable import HubCore
import HubLink
import NoodleCore
import XCTest

@MainActor final class HubComputerTransfersTests: XCTestCase {
    private func setupComputer(_ move: @escaping @Sendable (ComputerRequest, URL) async throws -> Int64)
        async throws -> (HubComputers, HubUser, UUID, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let owner = try access.addUser(named: "Ada"), id = UUID()
        access.setOwner(owner, ofComputer: id)
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            if request.operation == .list {
                response.computers = [RemoteComputer(id: id, name: "Desk", kind: "Desktop", state: "Running", symbol: "desktopcomputer")]
            } else if request.operation.isFileTransfer {
                let url = try ComputerTransferFiles.staging(root: root, id: XCTUnwrap(request.transferID), create: false)
                response.byteCount = try await move(request, url)
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        await computers.refresh()
        return (computers, owner, id, root)
    }

    func testOlderDeviceGetsOnlyTheOriginalAnswer() async throws {
        let (computers, owner, id, _) = try await setupComputer { request, url in
            if request.operation == .fileDownload { try Data([7]).write(to: url) }
            return 1
        }
        let piece = LinkComputerFilePiece(computerID: id, path: "/file", size: 1, offset: 0, data: Data([7]))
        let sent = try await computers.upload(piece, for: owner)
        guard case .done = sent else { return XCTFail("An old device cannot poll") }
        let fetch = LinkComputerFileFetch(computerID: id, path: "/file", offset: 0)
        let received = try await computers.download(fetch, for: owner)
        guard case .chunk(let data, let count) = received else { return XCTFail("Expected the first piece") }
        XCTAssertEqual(data, Data([7]))
        XCTAssertEqual(count, 1)
    }

    func testCancellationStopsTheCopyAndRemovesStagingInBothDirections() async throws {
        for upload in [true, false] {
            let started = expectation(description: "copy started")
            let stopped = expectation(description: "copy stopped")
            let (computers, owner, id, root) = try await setupComputer { _, _ in
                started.fulfill()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { stopped.fulfill(); throw error }
                return 1
            }
            let files = HubComputerFiles(computer: id) { request in
                switch request {
                case .uploadComputerFile(let piece): return try await computers.upload(piece, for: owner)
                case .downloadComputerFile(let fetch): return try await computers.download(fetch, for: owner)
                case .computerFileCopy(let id, let cancel): return try computers.computerFileCopy(id: id, cancel: cancel, for: owner)
                default: throw LinkError("Unexpected request.")
                }
            }
            let source = root.appendingPathComponent("item")
            try Data([7]).write(to: source)
            let operation = Task {
                if upload { return await files.upload(source) }
                let file = LinkComputerFile(name: "item", kind: "file", size: 1, modified: Date(), version: "1")
                return await files.download(file) != nil
            }
            await fulfillment(of: [started], timeout: 2)
            XCTAssertEqual(files.transfer?.copying, true)
            files.cancelTransfer()
            let succeeded = await operation.value
            XCTAssertFalse(succeeded)
            XCTAssertNil(files.problem)
            XCTAssertNil(files.transfer)
            await fulfillment(of: [stopped], timeout: 2)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("file-transfers").path), [])
        }
    }

    func testSlowCopyAnswersWithinTheDeviceWaitInBothDirections() async throws {
        let data = Data("a slow file".utf8)
        let (computers, owner, id, root) = try await setupComputer { request, url in
            try await Task.sleep(for: .milliseconds(600))
            if request.operation == .fileDownload { try data.write(to: url) }
            else { XCTAssertEqual(try Data(contentsOf: url), data) }
            return Int64(data.count)
        }
        let answerWait: Duration = .milliseconds(300)
        @MainActor @Sendable func answer(_ request: LinkRequest) async throws -> LinkResponse {
            switch request {
            case .uploadComputerFile(let piece):
                return try await computers.upload(piece, for: owner)
            case .downloadComputerFile(let fetch):
                return try await computers.download(fetch, for: owner)
            case .computerFileCopy(let id, let cancel):
                return try computers.computerFileCopy(id: id, cancel: cancel, for: owner)
            case .computerFiles: return .computerFiles(LinkComputerFolder(path: "/", files: []))
            default: throw LinkError("Unexpected request.")
            }
        }
        #if os(Linux)
        let hub = LinkIdentity(), device = LinkIdentity()
        let listener = try QUICListener.listen(certificates: root)(hub, 0, { $0 == device.publicKey }) { _, bytes in
            do {
                let response = try await answer(LinkProtocol.decode(bytes).get())
                return .response(LinkProtocol.encode(response))
            } catch { return .response(LinkProtocol.encode(LinkResponse.failure(error.localizedDescription))) }
        }
        try await listener.start()
        defer { listener.stop() }
        let endpoint = LinkEndpoint(host: "127.0.0.1", port: try XCTUnwrap(listener.port))
        let files = HubComputerFiles(computer: id) { request in
            let reply = try await LinkClient.exchange(LinkProtocol.encode(request), identity: device, hubKey: hub.publicKey,
                                                      endpoints: [endpoint], answerWait: answerWait)
            return try LinkProtocol.decodeResponse(reply.response)
        }
        #else
        let files = HubComputerFiles(computer: id) { request in
            let start = ContinuousClock.now
            defer { XCTAssertLessThan(start.duration(to: .now), answerWait) }
            return try await answer(request)
        }
        #endif
        let source = root.appendingPathComponent("item")
        try data.write(to: source)
        let sent = await files.upload(source)
        XCTAssertTrue(sent, files.problem ?? "")
        let file = LinkComputerFile(name: "item", kind: "file", size: Int64(data.count), modified: Date(), version: "1")
        let fetched = await files.download(file)
        let copy = try XCTUnwrap(fetched, files.problem ?? "")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: copy), data)
    }
}
