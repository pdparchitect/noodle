// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleCore
import NoodleToolConnections
@testable import ServerCore
import XCTest
#if os(Linux)
import Glibc
#endif

final class ServerToolCommandTests: XCTestCase {
    func testCustomBrowserAuthenticationCanBeConfiguredWithoutStartingSignIn() throws {
        let command = try ServerToolCommand.parse(["create", "Browser", "--person", "Ada", "--url", "https://fixture.invalid/mcp", "--auth", "oauth"])
        guard case .tools(.create(_, let settings)) = command else { return XCTFail("Not a create command") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        XCTAssertEqual(object["authentication"] as? String, "oauth")
    }

    func testCustomConnectionsDefaultToPendingBrowserSignInRatherThanAssumingNoAuthentication() throws {
        let command = try ServerToolCommand.parse(["create", "Browser", "--person", "Ada", "--url", "https://fixture.invalid/mcp"])
        guard case .tools(.create(_, let settings)) = command else { return XCTFail("Not a create command") }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        XCTAssertEqual(object["authentication"] as? String, "oauth")
    }

    func testCatalogShowsAuthenticationAndRuntimeAvailabilitySeparately() throws {
        let answer = try JSONDecoder().decode(HubAdminAnswer.self, from: Data(#"{"toolPresets":[{"id":"browser","name":"Browser fixture","fields":[],"kind":"MCP","authentication":"oauth","runtimeAvailable":true},{"id":"adapter","name":"Adapter fixture","fields":["tenant"],"kind":"API","authentication":"token","runtimeAvailable":false}]}"#.utf8))
        let rendered = try XCTUnwrap(ServerToolCommand.render(answer, detailed: false))
        XCTAssertTrue(rendered.contains("SIGN-IN"))
        XCTAssertTrue(rendered.contains("Browser"))
        XCTAssertTrue(rendered.contains("Adapter not loaded"))
    }
    func testCreateAndAssignmentUseTheSharedAdminCommands() throws {
        let command = try ServerToolCommand.parse(["create", "Work", "--person", "Ada", "--url", "https://fixture.invalid/mcp", "--auth", "token", "--header", "x-apikey"])
        guard case .tools(.create(let owner, let settings)) = command else { return XCTFail("Not a shared tool command") }
        XCTAssertEqual(owner, "Ada")
        XCTAssertEqual(settings.name, "Work")
        XCTAssertEqual(settings.authentication, .token)
        XCTAssertEqual(settings.tokenHeader, "x-apikey")
        XCTAssertEqual(try ServerToolCommand.parse(["assign", "Work", "--person", "Ada", "--bot", "James"]),
                       .tools(.assign(tool: "Work", person: "Ada", bot: "James", on: true)))
    }
    func testSecretsAreReadFromInputRatherThanArguments() throws {
        let command = try ServerToolCommand.parse(["credentials", "Work", "--person", "Ada", "--token-stdin"],
                                                  input: { Data("fixture-secret\n".utf8) })
        XCTAssertEqual(command, .tools(.credentials(tool: "Work", person: "Ada", secret: .token("fixture-secret"))))
        XCTAssertThrowsError(try ServerToolCommand.parse(["credentials", "Work", "--person", "Ada", "--token", "do-not-echo"])) { error in
            XCTAssertFalse(error.localizedDescription.contains("do-not-echo"))
        }
    }
    func testClientAndPairInputsAreTypedWithoutReturningTheirValues() throws {
        let client = try ServerToolCommand.parse(["credentials", "Work", "--person", "Ada", "--input", "-"],
            input: { Data(#"{"clientID":"client","clientSecret":"secret"}"#.utf8) })
        XCTAssertEqual(client, .tools(.credentials(tool: "Work", person: "Ada", secret: .client(id: "client", secret: "secret"))))
        let pair = try ServerToolCommand.parse(["credentials", "Work", "--person", "Ada", "--input", "-"],
            input: { Data(#"{"first":"first","second":"second"}"#.utf8) })
        XCTAssertEqual(pair, .tools(.credentials(tool: "Work", person: "Ada", secret: .pair(first: "first", second: "second"))))
    }
    func testMutationRequiresAPersonAndDeletionRequiresConfirmation() throws {
        XCTAssertThrowsError(try ServerToolCommand.parse(["delete", "Work"], confirm: { _ in true }))
        XCTAssertThrowsError(try ServerToolCommand.parse(["delete", "Work", "--person", "Ada"], confirm: { _ in false }))
        XCTAssertEqual(try ServerToolCommand.parse(["delete", "Work", "--person", "Ada", "--yes"]), .tools(.delete(tool: "Work", person: "Ada")))
        XCTAssertThrowsError(try ServerToolCommand.parse(["login", "Work", "--person", "Ada"]))
    }
    func testNoneAuthenticationIsAnExplicitChangeRatherThanAnOmittedOption() throws {
        let command = try ServerToolCommand.parse(["edit", "Work", "--person", "Ada", "--auth", "none"])
        guard case .tools(.edit(_, _, let settings)) = command else { return XCTFail("Not an edit") }
        XCTAssertEqual(settings.authentication, HubToolAuthentication.none)
    }
    func testMalformedOrMixedSecretInputDoesNotEchoValues() throws {
        for text in [#"{"token":"do-not-echo","clientID":"client","clientSecret":"secret"}"#, "do-not-echo", #"{"unknown":"do-not-echo"}"#] {
            XCTAssertThrowsError(try ServerToolInput.json(Data(text.utf8))) { error in
                XCTAssertFalse(error.localizedDescription.contains("do-not-echo"))
            }
        }
        XCTAssertThrowsError(try ServerToolInput.json(Data(repeating: 0x61, count: 16_385)))
    }

    func testJSONModeDoesNotPromptForSecrets() throws {
        let before = AdminCommandLine.json
        AdminCommandLine.json = true
        defer { AdminCommandLine.json = before }
        XCTAssertThrowsError(try ServerToolCommand.parse(["credentials", "Work", "--person", "Ada"], prompt: { _ in
            XCTFail("JSON mode prompted for a secret")
            return "fixture"
        }))
    }

    #if os(Linux)
    func testInterruptingASecretPromptRestoresTerminalEcho() throws {
        try secretPrompt(interrupting: true)
    }

    func testEnteringASecretRestoresEchoWithoutPrintingIt() throws {
        try secretPrompt(interrupting: false)
    }

    private func secretPrompt(interrupting: Bool) throws {
        var master: Int32 = -1, terminal: Int32 = -1
        guard openpty(&master, &terminal, nil, nil, nil) == 0 else { throw XCTSkip("No pseudo-terminal available") }
        defer { close(master); close(terminal) }
        var before = termios()
        XCTAssertEqual(tcgetattr(terminal, &before), 0)
        XCTAssertNotEqual(before.c_lflag & tcflag_t(ECHO), 0)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tool-prompt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("noodled.yaml")
        try "name: Prompt Test\ndata: \(root.path)/data\nsocket: \(root.path)/control.sock\n".write(to: config, atomically: true, encoding: .utf8)
        let program = Process(), output = Pipe()
        program.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("noodlectl")
        program.arguments = ["--config", config.path, "tool", "credentials", "Work", "--person", "Ada"]
        program.standardInput = FileHandle(fileDescriptor: terminal, closeOnDealloc: false)
        program.standardError = output
        program.standardOutput = FileHandle.nullDevice
        try program.run()
        defer { if program.isRunning { program.terminate(); program.waitUntilExit() } }
        var printed = Data()
        while !printed.suffix(7).elementsEqual(Data("Token: ".utf8)) {
            guard let next = try output.fileHandleForReading.read(upToCount: 1), !next.isEmpty else { return XCTFail("No secret prompt appeared") }
            printed.append(next)
        }
        if interrupting { XCTAssertEqual(kill(program.processIdentifier, SIGINT), 0) }
        else {
            let value = Array("terminal-fixture-secret\n".utf8)
            XCTAssertEqual(value.withUnsafeBytes { Glibc.write(master, $0.baseAddress, $0.count) }, value.count)
        }
        program.waitUntilExit()
        let remaining = try output.fileHandleForReading.readToEnd() ?? Data()
        XCTAssertNil(remaining.range(of: Data("terminal-fixture-secret".utf8)))
        var after = termios()
        XCTAssertEqual(tcgetattr(terminal, &after), 0)
        XCTAssertEqual(after.c_lflag & tcflag_t(ECHO), before.c_lflag & tcflag_t(ECHO))
        if interrupting {
            XCTAssertEqual(program.terminationReason, .uncaughtSignal)
            XCTAssertEqual(program.terminationStatus, SIGINT)
        } else {
            // No daemon runs in this fixture: the prompt succeeds, then the control socket is unavailable.
            XCTAssertEqual(program.terminationReason, .exit)
            XCTAssertEqual(program.terminationStatus, 69, String(data: remaining, encoding: .utf8) ?? "No error text")
        }
    }
    #endif

}

/// The command parser, authenticated control socket and shared owner/credential rules work together.
@MainActor final class ServerToolControlTests: XCTestCase {
    private var root: URL!
    private var socket: URL!
    private var hub: ServerHub!
    private var control: ServerControl!
    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/nt-\(UUID().uuidString.prefix(8))")
        let keys = root.appendingPathComponent("keys")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 32).write(to: keys.appendingPathComponent("noodle-tool-key"))
        let configuration = try ServerConfiguration(yaml: "name: Tools Test\ndata: \(root.path)/data\n")
        try FileManager.default.createDirectory(at: configuration.data, withIntermediateDirectories: true)
        let service = ToolConnectionService(namespace: "control-tools", credentialDirectory: configuration.data.appendingPathComponent("Credentials"),
            credentialEnvironment: ["CREDENTIALS_DIRECTORY": keys.path])
        hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") }, toolConnectionService: service)
        try hub.add("Ada"); try hub.add("Bob")
        socket = root.appendingPathComponent("control.sock")
        control = ServerControl(hub: hub, socket: socket)
        try control.start()
    }
    override func tearDown() async throws { control?.stop(); if let root { try? FileManager.default.removeItem(at: root) } }

    private func request(_ arguments: [String], input: Data = Data()) async throws -> HubAdminAnswer {
        let socket = socket!
        return try await Task.detached {
            let command = try ServerToolCommand.parse(arguments, confirm: { _ in false }, input: { input })
            return try ServerControl.admin(command, socket: socket)
        }.value
    }

    #if !os(Windows)
    func testCompletionOnlyAsksForPublicNamesOnThisServerAndForThisPerson() async throws {
        let file = root.appendingPathComponent("Hub one.yaml")
        try Data("name: Test\nsocket: \(socket.path)\n".utf8).write(to: file)
        let name = "Ada's notes $HOME;*"
        _ = try await request(["create", name, "--person", "Ada", "--url", "https://fixture.invalid/mcp", "--auth", "token"])
        _ = try await request(["credentials", name, "--person", "Ada", "--token-stdin"], input: Data("private\n".utf8))
        let owner = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bot = try hub.repository.createAgent(named: "Ada's bot").agent
        hub.access.setOwner(owner, ofBot: bot.id)

        func complete(_ arguments: [String], _ cursor: Int? = nil) async -> [String] {
            let words = ["--config", file.path] + arguments
            let answer = await AdminCommandLine.completion.candidates(words, at: (cursor ?? arguments.count) + 2) {
                try AdminCommandLine.names($0, $1)
            }
            guard case .words(let items) = answer else { XCTFail("Expected words"); return [] }
            return items
        }
        let people = await complete(["tool", "list", "--person"])
        XCTAssertEqual(people, ["Ada", "Bob"])
        let tools = await complete(["tool", "delete", "", "--person", "Ada"], 2)
        XCTAssertEqual(tools, [name])
        let other = await complete(["tool", "edit", "--person", "Bob"])
        XCTAssertEqual(other, [])
        let bots = await complete(["tool", "assign", name, "--person", "Ada", "--bot"])
        XCTAssertEqual(bots, ["Ada's bot"])
        let otherBots = await complete(["bot", "edit", "--person", "Bob"])
        XCTAssertEqual(otherBots, [])
        let catalog = await complete(["tool", "create", "Notes", "--preset"])
        XCTAssertTrue(catalog.contains("Notion"))
        let secret = await complete(["tool", "credentials", name, "--person", "Ada", "--client-id"])
        XCTAssertEqual(secret, [])
        let after = try await request(["list", "--person", "Ada"])
        XCTAssertEqual(after.tools?.map(\.name), [name])
        XCTAssertEqual(after.tools?.first?.credentialsStored, true)
    }
    #endif

    func testPerUserToolLifecycleAndAssignmentsThroughTheControlSocket() async throws {
        let created = try await request(["create", "Work", "--person", "Ada", "--url", "https://fixture.invalid/mcp", "--auth", "token"])
        let tool = try XCTUnwrap(created.tools?.first)
        let saved = try await request(["credentials", tool.id.uuidString, "--person", "Ada", "--token-stdin"], input: Data("fixture-control-secret\n".utf8))
        XCTAssertEqual(saved.tools?.first?.credentialsStored, true)
        XCTAssertNil(try JSONEncoder().encode(saved).range(of: Data("fixture-control-secret".utf8)))
        let listed = try await request(["list", "--person", "Ada"])
        XCTAssertEqual(listed.tools?.map(\.id), [tool.id])
        let bobs = try await request(["list", "--person", "Bob"])
        XCTAssertEqual(bobs.tools, [])
        let owner = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bot = try hub.repository.createAgent(named: "James").agent
        hub.access.setOwner(owner, ofBot: bot.id)
        let assigned = try await request(["assign", "Work", "--person", "Ada", "--bot", bot.id.uuidString])
        XCTAssertEqual(assigned.tools?.first?.botIDs, [bot.id])
        _ = try await request(["unassign", "Work", "--person", "Ada", "--bot", bot.id.uuidString])
        let renamed = try await request(["edit", "Work", "--person", "Ada", "--name", "Renamed"])
        XCTAssertEqual(renamed.tools?.first?.name, "Renamed")
        XCTAssertEqual(renamed.tools?.first?.credentialsStored, true)
        _ = try await request(["delete", tool.id.uuidString, "--person", "Ada", "--yes"])
        let remaining = try await request(["list", "--person", "Ada"])
        XCTAssertEqual(remaining.tools, [])
    }

    func testCrossPersonMutationIsRefusedByTheServer() async throws {
        let created = try await request(["create", "Work", "--person", "Bob", "--url", "https://fixture.invalid/mcp", "--auth", "token"])
        let id = try XCTUnwrap(created.tools?.first?.id)
        do {
            _ = try await request(["credentials", id.uuidString, "--person", "Ada", "--token-stdin"], input: Data("do-not-echo".utf8))
            XCTFail("Another person's credentials were changed")
        } catch { XCTAssertFalse(error.localizedDescription.contains("do-not-echo")) }
    }

    func testStandardPresetCanBePreparedForItsOwnerBeforeAuthentication() async throws {
        let catalog = try await request(["catalog"])
        XCTAssertTrue(catalog.toolPresets?.contains { $0.name == "Notion" } == true)
        let created = try await request(["create", "Ada's notes", "--person", "Ada", "--preset", "Notion"])
        let row = try XCTUnwrap(created.tools?.first)
        XCTAssertEqual(row.authentication, "oauth")
        XCTAssertFalse(row.credentialsStored)
        XCTAssertTrue(row.botIDs.isEmpty)
        let bobs = try await request(["list", "--person", "Bob"])
        XCTAssertTrue(bobs.tools?.isEmpty == true)
    }
}
