import ComputerBridge
@testable import ComputerTool
import Foundation
import Testing

/// `cp`, for people: a file between this machine and a computer named by its name or ID, through the transfers
/// upload and download use, starting the computer first, and never replacing a file on either side.
@Suite struct CopyCommandTests {
    private final class Provider: @unchecked Sendable {
        let lock = NSLock(), root: URL
        var files: [String: Data] = [:], started = 0
        var tools = RemoteComputer(id: UUID(), name: "Tools", kind: "Shell", state: "Stopped", symbol: "terminal")
        init(root: URL) { self.root = root }
        func answer(_ request: ComputerRequest) throws -> ComputerResponse {
            try lock.withLock {
                switch request.operation {
                case .list: return ComputerResponse(computers: [tools])
                case .start: started += 1; tools.state = "Running"; return .init()
                case .fileUpload, .fileDownload:
                    let payload = try ComputerTransferFiles.staging(root: root, id: request.transferID!, create: false)
                    if request.operation == .fileUpload { files[request.path!] = try Data(contentsOf: payload) }
                    else { try files[request.path!]!.write(to: payload) }
                    var response = ComputerResponse(); response.byteCount = Int64(files[request.path!]!.count); return response
                default: return .init()
                }
            }
        }
    }

    @Test func aKeyGoesUpAndComesBackAndNothingIsReplaced() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = folder.appendingPathComponent("staging"), back = folder.appendingPathComponent("back")
        for place in [root, back] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = Provider(root: root)
        let client = ComputerClient(environment: [:], directory: folder, stagingRoot: { root }) { try provider.answer($0) }
        try Data("secret".utf8).write(to: folder.appendingPathComponent("deploy.pem"))

        _ = try await client.copy(try ComputerCopy("deploy.pem", "tools:/home/agent/.ssh/deploy.pem"))
        #expect(provider.files["/home/agent/.ssh/deploy.pem"] == Data("secret".utf8))
        #expect(provider.started == 1, "A stopped computer starts first")

        let down = try await client.copy(try ComputerCopy("\(provider.tools.id.uuidString):/home/agent/.ssh/deploy.pem", back.path))
        #expect(down["localPath"] as? String == back.appendingPathComponent("deploy.pem").path, "Into a folder, under its own name")
        #expect(try Data(contentsOf: back.appendingPathComponent("deploy.pem")) == Data("secret".utf8))
        await #expect(throws: ComputerBridgeError.self) { try await client.copy(try ComputerCopy("Tools:/home/agent/.ssh/deploy.pem", back.path)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("file-transfers").path).isEmpty, "Nothing left waiting")
    }
}
