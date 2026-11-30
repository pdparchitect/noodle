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

    @Test func aCommandRunsAgainstTheProviderAndPrintsItsAnswer() async {
        let said = Said()
        let code = await ComputerCommandLine.run(["list"], name: "ncomputer", version: "1", client: client,
                                                 say: said.say, complain: said.complain)
        #expect(code == 0)
        #expect(said.output.contains("\"Lab\""))
        #expect(said.errors.isEmpty)
    }

    @Test func helpAndMistakesNameTheTool() async {
        let said = Said()
        #expect(await ComputerCommandLine.run(["help"], name: "ncomputer", version: "1", help: "Options: --config FILE.", client: client,
                                              say: said.say, complain: said.complain) == 0)
        #expect(said.output.hasSuffix("Options: --config FILE."))
        #expect(await ComputerCommandLine.run(["help", "nonsense"], name: "noodle-computer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 1)
        #expect(await ComputerCommandLine.run(["cp", "one"], name: "ncomputer", version: "1", client: client,
                                              say: said.say, complain: said.complain) == 1)
        #expect(said.errors == ["noodle-computer: Unknown command nonsense. Run noodle-computer help.",
                                "ncomputer: Use ncomputer cp FROM TO, one of them COMPUTER:PATH."])
    }
}
