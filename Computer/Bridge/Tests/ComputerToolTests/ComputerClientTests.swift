// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
@testable import ComputerTool
import Foundation
import Testing

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [ComputerRequest] = []
    func append(_ request: ComputerRequest) { lock.withLock { requests.append(request) } }
    var all: [ComputerRequest] { lock.withLock { requests } }
}

private let dev = RemoteComputer(id: UUID(), name: "Dev", kind: "Linux", state: "Running", symbol: "terminal")
private let lab = RemoteComputer(id: UUID(), name: "Lab", kind: "Linux", state: "Stopped", symbol: "terminal")

private func client(_ computers: [RemoteComputer], environment: [String: String] = [:], root: URL? = nil, calls: Calls = Calls(),
                    answer: @escaping @Sendable (ComputerRequest, URL?) throws -> ComputerResponse = { _, _ in ComputerResponse() }) -> ComputerClient {
    ComputerClient(environment: environment, directory: URL(fileURLWithPath: "/tmp"),
        stagingRoot: { try root ?? { throw ComputerBridgeError("No staging in this test.") }() }) { request in
        calls.append(request)
        if request.operation == .list { return ComputerResponse(computers: computers) }
        let payload = try request.transferID.map { try ComputerTransferFiles.staging(root: root!, id: $0, create: false) }
        return try answer(request, payload)
    }
}

@Suite struct ComputerClientTests {
    @Test func commandLineArgumentsBecomeAnOperationAndOptions() throws {
        let (operation, options) = try ComputerClient.parse(["write", "--computer", "Dev", "--terminal", "T", "--text", "ls"])
        #expect(operation == .terminalWrite)
        #expect(options["text"] as? String == "ls")
        #expect(throws: ComputerBridgeError.self) { try ComputerClient.parse(["present"]) }
        #expect(throws: ComputerBridgeError.self) { try ComputerClient.parse(["setOwner"]) }
        #expect(throws: ComputerBridgeError.self) { try ComputerClient.parse(["write", "--conversation", "C"]) }
    }

    @Test func eachCommandHasItsOwnHelp() {
        let write = ComputerClient.usage(for: "write")
        #expect(write?.contains("--terminal") == true && write?.contains("--base64") == true)
        #expect(write?.contains("download") == false)
        #expect(ComputerClient.usage(for: "present") == nil)
    }

    /// Help and the MCP instructions tell an agent how each kind it may be lent differs.
    @Test func theInstructionsDescribeEveryKindOfComputer() {
        let instructions = ComputerClient.instructions
        #if os(macOS)
        let facts = ["Windows", "PowerShell", "/C/Users/", "macOS 27", "still starting", "Local Mac", "SSH", "borrow"]
        #else
        let facts = ["Windows", "PowerShell", "/C/Users/", "still starting", "SSH", "this machine"]
        #endif
        for fact in facts {
            #expect(instructions.contains(fact), "\(fact)")
        }
        #expect(ComputerClient.usage.contains(instructions))
    }

    @Test func theComputerCanBeLeftOutWhenThereIsOnlyOne() async throws {
        let calls = Calls()
        _ = try await client([dev], calls: calls).run(.start, options: [:])
        #expect(calls.all.last?.computerID == dev.id)
        await #expect(throws: ComputerBridgeError.self) { try await client([dev, lab]).run(.start, options: [:]) }
        _ = try await client([dev, lab], environment: ["NOODLE_COMPUTER": "lab"], calls: calls).run(.start, options: [:])
        #expect(calls.all.last?.computerID == lab.id)
    }

    @Test func writingSendsTextWithEnterOrExactBytes() async throws {
        let calls = Calls(), terminal = UUID()
        _ = try await client([dev], calls: calls).run(.terminalWrite, options: ["terminal": terminal.uuidString, "text": "ls"])
        #expect(calls.all.last?.data == Data("ls\r".utf8))
        #expect(calls.all.last?.terminalID == terminal)
        _ = try await client([dev], calls: calls).run(.terminalWrite, options: ["terminal": terminal.uuidString, "base64": Data([3]).base64EncodedString()])
        #expect(calls.all.last?.data == Data([3]))
        await #expect(throws: ComputerBridgeError.self) { try await client([dev]).run(.terminalWrite, options: ["terminal": terminal.uuidString]) }
    }

    @Test func readingAnswersWithText() async throws {
        let result = try await client([dev]) { _, _ in ComputerResponse(data: Data("hello\n".utf8), offset: 6) }
            .run(.terminalRead, options: ["terminal": UUID().uuidString, "offset": "0"])
        #expect(result["text"] as? String == "hello\n")
        #expect(result["data"] == nil && result["version"] == nil)
    }

    @Test func makingOneTakesItsTemplateAndName() async throws {
        let calls = Calls()
        _ = try await client([], calls: calls).run(.create, options: ["template": "ubuntu", "name": "Build box"])
        #expect(calls.all.last?.computer == ComputerDraft(template: "ubuntu", name: "Build box"))
        #expect(calls.all.last?.computerID == nil)
    }

    @Test func uploadsAndDownloadsMoveFilesBetweenThisMacAndTheGuest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: local)
        let calls = Calls()
        _ = try await client([dev], root: root, calls: calls) { request, payload in
            let staged = try Data(contentsOf: payload!)
            #expect(staged == Data("notes".utf8))
            var response = ComputerResponse(); response.byteCount = 5; response.path = request.path; return response
        }.run(.fileUpload, options: ["source": local.path, "destination": "/root/notes.txt"])
        #expect(calls.all.last?.path == "/root/notes.txt")
        let back = root.appendingPathComponent("back.txt")
        let result = try await client([dev], root: root) { _, payload in
            try Data("guest".utf8).write(to: payload!)
            var response = ComputerResponse(); response.byteCount = 5; return response
        }.run(.fileDownload, options: ["source": "/etc/hostname", "destination": back.path])
        #expect(try Data(contentsOf: back) == Data("guest".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: back.path)[.posixPermissions] as? Int) == 0o600, "Only its person reads it")
        #expect(result["localPath"] as? String == back.path)
        await #expect(throws: ComputerBridgeError.self) {
            try await client([dev], root: root).run(.fileDownload, options: ["source": "/etc/hostname", "destination": back.path])
        }
    }

    /// A Windows path is taken as Windows writes it, with either slash, and as transfers write it.
    @Test func aWindowsPathIsTakenHoweverItIsWritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: local)
        for written in [#"C:\Users\agent\notes.txt"#, "C:/Users/agent/notes.txt", "/C/Users/agent/notes.txt", "c:\\Users\\agent\\notes.txt"] {
            let calls = Calls()
            _ = try await client([dev], root: root, calls: calls) { request, _ in
                var response = ComputerResponse(); response.byteCount = 5; response.path = request.path; return response
            }.run(.fileUpload, options: ["source": local.path, "destination": written])
            #expect(calls.all.last?.path == "/C/Users/agent/notes.txt", "\(written)")
        }
    }

    /// A name is matched whichever apostrophe or quote it was typed with: a computer named on a Mac or a phone has
    /// typographic ones a terminal does not type.
    @Test func aNameMatchesWhicheverApostropheItWasTypedWith() async throws {
        let james = RemoteComputer(id: UUID(), name: "James’s Computer", kind: "Windows", state: "Running", symbol: "pc")
        let calls = Calls()
        _ = try await client([james, dev], calls: calls).run(.start, options: ["computer": "james's computer"])
        #expect(calls.all.last?.computerID == james.id)
    }

    @Test func theToolsAreWhatOutsideAppsMayCall() throws {
        let names = Set(ComputerClient.tools().compactMap { $0["name"] as? String })
        #expect(names == Set(ComputerOperation.externalCases.map(\.command)))
        #expect(!names.contains("present") && !names.contains("surfaceStream") && !names.contains("setOwner"))
    }
}
