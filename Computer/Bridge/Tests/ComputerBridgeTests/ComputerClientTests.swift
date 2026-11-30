#if canImport(Darwin) || canImport(Glibc)
import Foundation
import XCTest
@testable import ComputerBridge

/// The client people and agents use, `ncomputer`, the same on every system: what it does over whichever connection
/// reaches the provider. A stand-in provider keeps files in memory.
final class ComputerClientTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("staging"), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private final class Provider: @unchecked Sendable {
        let lock = NSLock()
        var files: [String: Data] = [:]
        var started = 0
        let tools = RemoteComputer(id: UUID(), name: "Tools", kind: "Shell", state: "Stopped", symbol: "terminal")
        let twins = [RemoteComputer(id: UUID(), name: "Twin", kind: "Shell", state: "Running", symbol: "terminal"),
                     RemoteComputer(id: UUID(), name: "twin", kind: "Shell", state: "Running", symbol: "terminal")]
        func answer(_ request: ComputerRequest, staging: URL?) throws -> ComputerResponse {
            lock.lock(); defer { lock.unlock() }
            switch request.operation {
            case .list: return ComputerResponse(computers: [tools] + twins)
            case .start: started += 1; return .init()
            case .fileUpload, .fileDownload:
                let payload = try ComputerTransferFiles.staging(root: staging!, id: request.transferID!, create: false)
                var response = ComputerResponse()
                if request.operation == .fileUpload {
                    files[request.path!] = try Data(contentsOf: payload)
                } else {
                    guard let data = files[request.path!] else { throw ComputerBridgeError("No such file.") }
                    try data.write(to: payload)
                }
                response.byteCount = Int64(files[request.path!]?.count ?? 0)
                return response
            default: return .init()
            }
        }
    }

    private func client(_ provider: Provider) -> ComputerClient {
        let staging = folder.appendingPathComponent("staging")
        return ComputerClient(staging: { staging }) { request, staging in try provider.answer(request, staging: staging) }
    }

    func testAComputerIsNamedByItsNameOrItsID() async throws {
        let provider = Provider()
        let client = client(provider)
        let byName = try await client.computer("tools")
        XCTAssertEqual(byName.id, provider.tools.id)
        let byID = try await client.computer(provider.twins[1].id.uuidString)
        XCTAssertEqual(byID.id, provider.twins[1].id)
        do {
            _ = try await client.computer("twin")
            XCTFail("Picked one of two")
        } catch { XCTAssertEqual(error.localizedDescription, "More than one computer is named twin; name it by its ID, from ncomputer list.") }
    }

    func testAFileGoesUpAndComesBackAndNothingIsReplaced() async throws {
        let provider = Provider()
        let client = client(provider)
        let key = folder.appendingPathComponent("deploy.pem")
        try Data("secret".utf8).write(to: key)
        let up = try await client.copy(try ComputerCopy(key.path, "Tools:/home/agent/.ssh/deploy.pem"))
        XCTAssertEqual(up.bytes, 6)
        XCTAssertEqual(provider.files["/home/agent/.ssh/deploy.pem"], Data("secret".utf8))
        XCTAssertEqual(provider.started, 1, "A stopped computer starts first")

        let back = folder.appendingPathComponent("back")
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        let down = try await client.copy(try ComputerCopy("Tools:/home/agent/.ssh/deploy.pem", back.path))
        XCTAssertEqual(down.local.lastPathComponent, "deploy.pem", "Into a folder, under its own name")
        XCTAssertEqual(try Data(contentsOf: down.local), Data("secret".utf8))
        do {
            _ = try await client.copy(try ComputerCopy("Tools:/home/agent/.ssh/deploy.pem", back.path))
            XCTFail("Replaced a local file")
        } catch { XCTAssertTrue(error.localizedDescription.contains("is there already"), error.localizedDescription) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("staging/file-transfers").path), [],
                       "Nothing is left waiting")
    }
}
#endif
