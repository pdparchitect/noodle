// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Darwin
import Foundation
import NoodleCore
import NoodleAppleRuntime

@main struct AppleAgent {
    static func main() async {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--build-capabilities"] {
            print("{\"apple27\":\(AppleModel.compiledWithMacOS27Support)}")
            return
        }
        if args == ["--inspect"] || (args.count == 3 && args[0] == "--inspect" && args[1] == "--models-directory") {
            let models = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
            do { try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(AppleModel.inspection(version: version, modelsDirectory: models)) + Data([10])) }
            catch { exit(1) }
            return
        }
        if args == ["--version"] { print(version); return }
        if args == ["--help"] { print("Usage: NoodleAppleAgent --serve | --inspect [--models-directory PATH] | --generate-image | --build-capabilities | --version"); return }
        // One image for the Images tool: the request as JSON on standard input, the PNG on standard output.
        if args == ["--generate-image"] {
            do {
                let request = try JSONDecoder().decode(ImageGenerationRequest.self, from: FileHandle.standardInput.readToEnd() ?? Data())
                try FileHandle.standardOutput.write(contentsOf: ImageGeneration.png(request))
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
            return
        }
        guard args == ["--serve"] else { fputs("Use --serve or --inspect.\n", stderr); exit(2) }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        termination.setEventHandler { AppleCommand.stopAll(); exit(0) }
        termination.resume()
        let server = AppleACPServer(workspace: URL(fileURLWithPath: FileManager.default.currentDirectoryPath), version: version)
        // Read away from inference so cancellation is accepted during tool calls.
        await Task.detached {
            var pending = Data()
            while true {
                let data = FileHandle.standardInput.availableData
                if data.isEmpty { break }
                for byte in data {
                    if byte == 10 {
                        if let object = try? JSONSerialization.jsonObject(with: pending) as? [String: Any] {
                            await server.receive(object)
                        }
                        pending.removeAll(keepingCapacity: true)
                    } else {
                        pending.append(byte)
                        if pending.count > 1_048_576 { AppleCommand.stopAll(); exit(2) }
                    }
                }
            }
            await server.shutdown()
        }.value
        withExtendedLifetime(termination) {}
    }
}

@MainActor private final class AppleACPServer {
    private let workspace: URL
    private let version: String
    private let output = RPCOutput()
    private var initialized = false
    private var sessionID: String?
    private var modelIdentifier: String?
    private var remoteAccess: AppleRemoteAccess?
    private var turn: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var turnDeadline: AppleTurnDeadline?
    private var timeout: AppleTurnDeadline.Limit?
    private var turnID: UUID?
    private struct State: Codable { let id: String }

    init(workspace: URL, version: String) { self.workspace = workspace; self.version = version }

    func receive(_ object: [String: Any]) {
        guard let method = object["method"] as? String else { return }
        let id = object["id"]
        let params = object["params"] as? [String: Any] ?? [:]
        func result(_ value: [String: Any]) { if let id { output.send(["id": id, "result": value]) } }
        do {
            if method == "initialize" {
                guard params["protocolVersion"] as? Int == 1 else { throw HarnessSetupError("Unsupported ACP version.") }
                initialized = true
                result(["protocolVersion": 1, "agentCapabilities": ["loadSession": true],
                        "agentInfo": ["name": "noodle-apple", "version": version], "authMethods": []])
                return
            }
            guard initialized else { throw HarnessSetupError("Initialize the harness first.") }
            if method == "session/cancel" {
                if params["sessionId"] as? String == sessionID { turn?.cancel(); AppleCommand.stopAll() }
                return
            }
            guard turn == nil else { throw HarnessSetupError("A turn is already running.") }
            switch method {
            case "session/new", "session/load":
                guard let cwd = params["cwd"] as? String,
                      URL(fileURLWithPath: cwd).resolvingSymlinksInPath() == workspace.resolvingSymlinksInPath() else {
                    throw HarnessSetupError("The session must use the bot workspace selected by Agent Host.")
                }
                _ = try AgentStorageLayout.containing(workspace)
                // The selected model is validated on set_model and loaded at the
                // first prompt. Local models do not require Apple Intelligence.
                let file = workspace.appendingPathComponent(".noodle/apple/session.json")
                if method == "session/load" {
                    guard let data = try? Data(contentsOf: file), let state = try? JSONDecoder().decode(State.self, from: data),
                          UUID(uuidString: state.id) != nil, params["sessionId"] as? String == state.id else {
                        throw HarnessSetupError("Session not found")
                    }
                    sessionID = state.id
                } else {
                    let newID = UUID().uuidString.lowercased()
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try AtomicFile.write(JSONEncoder().encode(State(id: newID)), to: file)
                    sessionID = newID
                }
                result(["sessionId": sessionID!, "models": ["currentModelId": modelIdentifier ?? "default"]])
            case "session/set_model":
                try requireSession(params)
                let layout = try AgentStorageLayout.containing(workspace)
                let repository = layout.package.deletingLastPathComponent().deletingLastPathComponent()
                guard let model = params["modelId"] as? String else {
                    throw HarnessSetupError("The Apple harness does not support the selected model.")
                }
                if let remote = RemoteModelID(model) {
                    let wire = (params["_meta"] as? [String: Any])?["noodle/remote"] as? [String: Any] ?? [:]
                    let access = try RemoteModelAccess(wire)
                    guard remote.isOffered, let provider = RemoteProviders.provider(id: remote.providerID, baseURL: access.baseURL) else {
                        throw HarnessSetupError("Noodle no longer offers this remote model. Choose another model in the bot’s settings.")
                    }
                    guard !access.apiKey.isEmpty || !provider.requiresKey else {
                        throw HarnessSetupError("Noodle did not pass this bot the account’s API key.")
                    }
                    remoteAccess = AppleRemoteAccess(apiKey: access.apiKey, effort: wire["effort"] as? String, model: access.model,
                                                     baseURL: access.baseURL)
                } else {
                    if model != "default" { _ = try AppleLocalModelStore(repository: repository).model(id: model) }
                    remoteAccess = nil
                }
                modelIdentifier = model
                // Report the accepted identifier, including the account scope used by the usage ledger.
                result(["models": ["currentModelId": model]])
            case "session/prompt":
                try requireSession(params)
                guard let id, let prompt = params["prompt"] as? [[String: Any]],
                      prompt.count == 1, prompt[0]["type"] as? String == "text",
                      let wake = prompt[0]["text"] as? String,
                      !wake.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw HarnessSetupError("Expected a text prompt.")
                }
                let session = sessionID!, writer = output, workspace = workspace, model = modelIdentifier, remote = remoteAccess
                let token = UUID()
                turnID = token
                timeout = nil
                turnDeadline = AppleTurnDeadline(now: ProcessInfo.processInfo.systemUptime)
                turn = Task { [weak self] in
                    guard let agent = self else { return }
                    do {
                        try await AppleModel.respond(workspace: workspace, modelIdentifier: model, remote: remote, wake: wake,
                            onEvent: { [weak agent] event in
                                // Await delivery so the last tool result cannot
                                // arrive after the prompt response closes the turn.
                                await agent?.emitActivity(event, sessionID: session, token: token)
                            }, onActivity: { [agent] in
                            Task { @MainActor [weak agent] in
                                guard agent?.turnID == token else { return }
                                agent?.turnDeadline?.noteActivity(at: ProcessInfo.processInfo.systemUptime)
                                writer.send(["method": "session/update", "params": ["sessionId": session,
                                    "update": ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Working"]]]])
                            }
                        })
                        writer.send(["id": id, "result": ["stopReason": "end_turn"]])
                    } catch is CancellationError {
                        if let timeout = self?.timeout { writer.error(id, timeout.message) }
                        else { writer.send(["id": id, "result": ["stopReason": "cancelled"]]) }
                    } catch { writer.error(id, error.localizedDescription) }
                    self?.deadline?.cancel()
                    self?.turn = nil
                    self?.turnDeadline = nil
                    self?.turnID = nil
                }
                deadline = Task { [weak self] in
                    while let self, self.turnID == token, let limit = self.turnDeadline {
                        let now = ProcessInfo.processInfo.systemUptime
                        if let exceeded = limit.exceeded(at: now) {
                            self.timeout = exceeded
                            self.turn?.cancel()
                            AppleCommand.stopAll()
                            return
                        }
                        do { try await Task.sleep(for: .seconds(limit.remaining(at: now))) }
                        catch { return }
                    }
                }
            default: output.error(id, "Unsupported method.", code: -32601)
            }
        } catch { output.error(id, error.localizedDescription) }
    }

    private func requireSession(_ params: [String: Any]) throws {
        guard let sessionID, params["sessionId"] as? String == sessionID else { throw HarnessSetupError("Session not found") }
    }
    private func emitActivity(_ event: AppleActivityEvent, sessionID: String, token: UUID) {
        guard turnID == token else { return }
        output.send(event.message(sessionID: sessionID))
    }
    func shutdown() { turn?.cancel(); deadline?.cancel(); AppleCommand.stopAll() }
}

private final class RPCOutput: @unchecked Sendable {
    private let lock = NSLock()
    func send(_ object: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        var object = object; object["jsonrpc"] = "2.0"
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            try? FileHandle.standardOutput.write(contentsOf: data + Data([10]))
        }
    }
    func error(_ id: Any?, _ message: String, code: Int = -32000) {
        guard let id else { return }
        send(["id": id, "error": ["code": code, "message": message]])
    }
}
