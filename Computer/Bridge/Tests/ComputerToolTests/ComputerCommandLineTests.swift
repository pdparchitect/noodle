// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
@testable import ComputerTool
import Foundation
import Testing

private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var out: [String] = [], err: [String] = []
    func say(_ text: String) { lock.withLock { out.append(text) } }
    func complain(_ text: String) { lock.withLock { err.append(text) } }
    var output: String { lock.withLock { out.joined(separator: "\n") } }
    var errors: [String] { lock.withLock { err } }
}

/// The Mac's noodle-computer and Linux's ncomputer are one command line: the same commands, help and MCP server, each
/// saying only its name and how it reaches its provider.
@Suite struct ComputerCommandLineTests {
    private let lab = RemoteComputer(id: UUID(), name: "Lab", kind: "Linux", state: "Stopped", symbol: "terminal")

    private func client() -> ComputerClient {
        let lab = lab
        return ComputerClient(environment: [:], directory: URL(fileURLWithPath: "/tmp"),
                              stagingRoot: { throw ComputerBridgeError("No staging here.") }) { request in
            request.operation == .list ? ComputerResponse(computers: [lab]) : ComputerResponse()
        }
    }

    @Test func aCommandRunsAgainstTheProviderAndPrintsItsAnswerForPeople() async {
        let said = Said()
        let code = await ComputerCommandLine.run(["list"], name: "ncomputer", version: "1", client: client,
                                                 say: said.say, complain: said.complain)
        #expect(code == 0)
        #expect(said.output == "Lab  Linux  Stopped  \(lab.id.uuidString)")
        #expect(said.errors.isEmpty)
    }

    /// With --json, one document for scripts with its version, and a failure as the error object with its code.
    @Test func scriptsGetOneJSONDocumentAndACodedFailure() async throws {
        let said = Said()
        #expect(await ComputerCommandLine.run(["list", "--json"], name: "ncomputer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 0)
        let document = try #require(try JSONSerialization.jsonObject(with: Data(said.output.utf8)) as? [String: Any])
        #expect(document["version"] as? Int == 1)
        #expect((document["computers"] as? [[String: Any]])?.first?["name"] as? String == "Lab")
        #expect(await ComputerCommandLine.run(["start", "--json", "--computer", "Den"], name: "ncomputer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 1)
        let failure = try #require(try JSONSerialization.jsonObject(with: Data((said.errors.last ?? "").utf8)) as? [String: Any])
        #expect(failure["code"] as? String == "not-found")
    }

    @Test func helpAndMistakesNameTheTool() async {
        let said = Said()
        #expect(await ComputerCommandLine.run(["help"], name: "ncomputer", version: "1", help: "Options: --config FILE.", client: client,
                                              say: said.say, complain: said.complain) == 0)
        #expect(said.output.hasSuffix("Options: --config FILE."))
        // Used wrongly: 64, as every Noodle command line says.
        #expect(await ComputerCommandLine.run(["help", "nonsense"], name: "noodle-computer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 64)
        #expect(await ComputerCommandLine.run(["cp", "one"], name: "ncomputer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 64)
        #expect(said.errors == ["noodle-computer: Unknown command nonsense. Run noodle-computer help.",
                                "ncomputer: Use ncomputer cp FROM TO, one of them COMPUTER:PATH."])
    }
}
