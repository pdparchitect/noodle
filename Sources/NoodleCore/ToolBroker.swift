// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import ProductIdentity

public enum ToolBridgeAction: String, Codable, Sendable { case providers, status, tools, inspect, call }

/// One agent request for any tool provider. The app authenticates `session`,
/// resolves the agent's assignments and answers through `ToolBroker`.
public struct ToolBridgeRequest: Codable, Sendable {
    public let id: UUID
    public let session: String
    public let action: ToolBridgeAction
    public let provider: String?
    public let tool: String?
    public let arguments: Data?
    /// Workspace-relative directory the command ran in; file arguments resolve against it.
    public let currentDirectory: String
    public let expiresAt: Date
    /// Whether a script made the call: what it returns goes to the script, not to the bot, so a tool need not cut it short.
    public let scripted: Bool?
    public init(id: UUID = UUID(), session: String, action: ToolBridgeAction, provider: String? = nil, tool: String? = nil,
                arguments: Data? = nil, currentDirectory: String = "", expiresAt: Date = Date().addingTimeInterval(120), scripted: Bool? = nil) {
        self.id = id; self.session = session; self.action = action; self.provider = provider; self.tool = tool
        self.arguments = arguments; self.currentDirectory = currentDirectory; self.expiresAt = expiresAt; self.scripted = scripted
    }
}

public typealias ToolBridgeResponse = MCPBridgeResponse

public enum ToolBroker {
    public static let path = ".noodle/tool-bridge"
    public static let defaultTimeout: TimeInterval = 120

    /// How long the broker waits for a tool. A connection's service keeps its own, usually shorter, limit, so it gets the
    /// longest any tool may have.
    static func timeout(_ descriptor: ToolDescriptor, of kind: ToolProviderKind) -> TimeInterval {
        kind == .connection ? 3600 : descriptor.timeout ?? defaultTimeout
    }

    /// The caller gets an answer at the deadline even when the provider cannot be cancelled.
    static func withTimeout(_ seconds: TimeInterval, tool: String, _ work: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            let task = Task {
                do { let value = try await work(); if once.claim() { continuation.resume(returning: value) } }
                catch { if once.claim() { continuation.resume(throwing: error) } }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard once.claim() else { return }
                task.cancel()
                continuation.resume(throwing: ToolProviderError("\(tool) timed out after \(Int(seconds)) seconds. Verify any action before retrying."))
            }
        }
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var claimed = false
        func claim() -> Bool { lock.withLock { if claimed { return false }; claimed = true; return true } }
    }

    /// Provider-independent dispatch. `assignments` reads what the host currently grants
    /// this agent; it is read again after a call, and nothing in the request can widen it.
    public static func perform(_ request: ToolBridgeRequest, registry: ToolProviderRegistry,
                               assignments current: @escaping @Sendable () -> ToolAssignments,
                               context base: ToolCallContext, host: ToolHostServices = .none, approved: Bool = false) async throws -> Data {
        let assignments = current()
        let context = ToolCallContext(agentID: base.agentID, workspace: base.workspace, assignments: assignments, scripted: request.scripted == true)
        if request.action == .providers || request.action == .status {
            guard request.provider == nil, request.tool == nil, request.arguments == nil else { throw ToolProviderError("Invalid tool request.") }
            if request.action == .status { return try registry.status(for: context.agentID) }
            let kinds = registry.kinds()
            let providers = registry.manifests(assignments: assignments).map {
                ["id": $0.id, "title": $0.title, "summary": $0.summary, "kind": kinds[$0.id]?.rawValue ?? ""]
            }
            return try JSONSerialization.data(withJSONObject: ["providers": providers], options: [.sortedKeys])
        }
        guard let id = request.provider, (request.tool != nil) == (request.action != .tools),
              request.action == .call || request.arguments == nil else { throw ToolProviderError("Invalid tool request.") }
        let provider = try registry.provider(id, assignments: assignments)
        let list = try await provider.tools(context: context)
        if request.action == .tools { _ = try ToolDescriptor.list(mcp: list); return list }
        guard let descriptor = try ToolDescriptor.list(mcp: list).first(where: { $0.name == request.tool }) else {
            throw ToolProviderError("The \(id) provider has no tool named \(request.tool ?? "").")
        }
        if request.action == .inspect {
            let tools = (try JSONSerialization.jsonObject(with: list) as? [String: Any])?["tools"] as? [[String: Any]] ?? []
            var tool = tools.first { $0["name"] as? String == descriptor.name } ?? [:]
            // The command line treats a connection's arguments differently; see ToolCLI.
            tool["_meta"] = (tool["_meta"] as? [String: Any] ?? [:]).merging(["noodle/kind": provider.kind.rawValue]) { $1 }
            return try JSONSerialization.data(withJSONObject: tool, options: [.sortedKeys])
        }
        let (authorized, used) = try authorize(descriptor, provider: provider.manifest, arguments: request.arguments ?? Data("{}".utf8),
                                               assignments: assignments)
        let (arguments, conversation) = try conversation(descriptor, arguments: authorized, agent: context.agentID, host: host)
        let links = try linked(descriptor, arguments: arguments, conversation: conversation, agent: context.agentID, host: host)
        // A destructive tool waits for the person; `approved` is their decision, made in the app. One they approved the
        // tool for, for a while, runs now instead, recorded as their decision.
        if descriptor.destructive, !approved {
            if let grant = host.granted(context.agentID, provider.manifest.id, descriptor.name), let finish = host.finish {
                return try await runGranted(grant, descriptor, provider: provider.manifest, arguments: arguments, conversation: conversation,
                                            currentDirectory: request.currentDirectory, registry: registry, assignments: current,
                                            context: base, host: host, finish: finish)
            }
            return try hold(descriptor, provider: provider.manifest, arguments: arguments, conversation: conversation,
                            currentDirectory: request.currentDirectory, agent: context.agentID, host: host)
        }
        let directory = request.currentDirectory.isEmpty ? context.workspace
            : context.workspace.appendingPathComponent(try ComputerWorkspaceFiles.relativePath(
                request.currentDirectory, currentDirectory: context.workspace, workspace: context.workspace))
        let files = try ToolFileArguments.open(descriptor, arguments: arguments, currentDirectory: directory, workspace: context.workspace)
        var succeeded = false
        defer {
            for file in files {
                try? file.handle.close()
                // A failed call must not leave the empty file the broker created for it.
                if !succeeded, file.access == .write { ToolFileArguments.discard(file, workspace: context.workspace) }
            }
        }
        let revoked = ToolProviderError("This \(used.first?.kind ?? "resource") is no longer assigned to this bot. The action may already have happened.")
        let stillAllowed: @Sendable () -> Bool = { [used] in
            let latest = current()
            return used.allSatisfy { latest.assigned($0.id, kind: $0.kind) != nil } && registry.manifests(assignments: latest).contains { $0.id == id }
        }
        // A call made for a conversation stays allowed only while the bot is in it and any link it named is still posted there.
        let stillInConversation: @Sendable () -> Bool = { [conversation] in
            conversation.map { id in host.isMember(context.agentID, id) && links.allSatisfy { host.isPosted($0, context.agentID, id) } } != false
        }
        let checked = ToolCallContext(agentID: context.agentID, workspace: context.workspace, assignments: assignments,
                                      scripted: context.scripted, authorize: {
            guard stillAllowed(), stillInConversation() else { throw revoked }
        })
        let outcome: Result<Data, Error>
        do {
            outcome = .success(try await registry.trackCall(provider: id, tool: descriptor.name, context: checked) {
                try await withTimeout(timeout(descriptor, of: provider.kind), tool: descriptor.name) {
                    try await provider.call(descriptor.name, arguments: arguments, files: files, context: checked)
                }
            })
        } catch { outcome = .failure(error) }
        // A resource unassigned while the call ran must not deliver its result or its files.
        // This holds whether the provider returned, failed, or stopped at its own checkpoint.
        let latest = current()
        guard stillAllowed() else {
            for resource in used where latest.assigned(resource.id, kind: resource.kind) == nil { host.revoked(resource.kind, resource.id, context.agentID) }
            throw revoked
        }
        guard stillInConversation() else {
            throw ToolProviderError("You are no longer a participant in that conversation, or what it shared was withdrawn. The action may already have happened.")
        }
        let result = try unheld(outcome.get())
        let filtered = try post(filter(result, descriptor: descriptor, assignments: latest), descriptor: descriptor,
                                conversation: conversation, agent: context.agentID, host: host)
        succeeded = (try? JSONSerialization.jsonObject(with: filtered) as? [String: Any])?["isError"] as? Bool != true
        return filtered
    }

    /// A provider's result never carries the held marker, whatever its kind: only the broker's own hold says a call
    /// did not run, so no tool can pass off what it did as waiting for the person.
    static func unheld(_ result: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: result) as? [String: Any], var meta = object["_meta"] as? [String: Any],
              meta[AgentApproval.heldMarker] != nil else { return result }
        meta[AgentApproval.heldMarker] = nil
        object["_meta"] = meta.isEmpty ? nil : meta
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Verifies every declared resource argument and re-encodes what was verified, so the
    /// provider can never read a different identifier out of the same bytes.
    static func authorize(_ descriptor: ToolDescriptor, provider: ToolProviderManifest, arguments: Data,
                          assignments: ToolAssignments) throws -> (Data, [(kind: String, id: String)]) {
        guard var object = try JSONSerialization.jsonObject(with: arguments) as? [String: Any] else {
            throw ToolProviderError("Tool arguments must be a JSON object.")
        }
        if let missing = descriptor.required.first(where: { object[$0] == nil || object[$0] is NSNull }) {
            throw ToolProviderError("The \(descriptor.name) tool needs --\(missing).")
        }
        var used: [(kind: String, id: String)] = []
        for parameter in descriptor.resourceParameters {
            guard let value = object[parameter.name] else { continue }
            guard let id = value as? String, let assigned = assignments.assigned(id, kind: parameter.kind) else {
                throw ToolProviderError("This \(parameter.kind) is not assigned to you.")
            }
            object[parameter.name] = assigned
            used.append((parameter.kind, assigned))
        }
        // Fail closed: a provider that exists because of an assignment may only run tools
        // that say which assigned resource they act on, or that list them for filtering.
        if let kind = provider.activation.resource, descriptor.resourceList?.kind != kind, !used.contains(where: { $0.kind == kind }) {
            throw ToolProviderError(descriptor.resourceParameters.contains { $0.kind == kind }
                ? "Specify which assigned \(kind) to use."
                : "The \(descriptor.name) tool does not declare which \(kind) it uses, so \(ProductIdentity.current.name) will not run it.")
        }
        return (try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), used)
    }

    /// Verifies a declared conversation argument the same way as a resource: refuse before
    /// the provider runs, and forward the canonical spelling.
    static func conversation(_ descriptor: ToolDescriptor, arguments: Data, agent: UUID, host: ToolHostServices) throws -> (Data, UUID?) {
        guard let name = descriptor.conversationParameter, var object = try JSONSerialization.jsonObject(with: arguments) as? [String: Any],
              let value = object[name] else { return (arguments, nil) }
        guard let id = (value as? String).flatMap(UUID.init(uuidString:)), host.isMember(agent, id) else {
            throw ToolProviderError("You are not a participant in that conversation.")
        }
        object[name] = id.uuidString
        return (try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), id)
    }

    /// Verifies every declared conversation link against the verified conversation: someone
    /// sent it there, and the bot is a participant. Returns the links the call depends on.
    static func linked(_ descriptor: ToolDescriptor, arguments: Data, conversation: UUID?, agent: UUID, host: ToolHostServices) throws -> [URL] {
        guard !descriptor.linkParameters.isEmpty, let object = try JSONSerialization.jsonObject(with: arguments) as? [String: Any] else { return [] }
        return try descriptor.linkParameters.compactMap { name in
            guard let value = object[name] else { return nil }
            guard let conversation else { throw ToolProviderError("Name the conversation the link was shared in.") }
            guard let link = (value as? String).flatMap(URL.init(string:)), link.scheme != nil, host.isPosted(link, agent, conversation) else {
                throw ToolProviderError("That link has not been shared in this conversation.")
            }
            return link
        }
    }

    /// Consumes `_meta["noodle/post"]`. Only a verified conversation can receive it, and
    /// membership is read again because the call may have taken minutes.
    static func post(_ result: Data, descriptor: ToolDescriptor, conversation: UUID?, agent: UUID, host: ToolHostServices) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: result) as? [String: Any], var meta = object["_meta"] as? [String: Any],
              let requested = meta["noodle/post"] else { return result }
        if object["isError"] as? Bool == true { return result }
        guard let conversation, let payload = requested as? [String: Any] else {
            throw ToolProviderError("The \(descriptor.name) tool tried to post without a conversation \(ProductIdentity.current.name) verified.")
        }
        let post = try ToolPost(payload)
        guard host.isMember(agent, conversation) else { throw ToolProviderError("You are no longer a participant in that conversation.") }
        let attachment = try host.post(post, agent, conversation)
        meta["noodle/post"] = nil
        object["_meta"] = meta.isEmpty ? nil : meta
        var structured = object["structuredContent"] as? [String: Any] ?? [:]
        structured["attachmentID"] = attachment.uuidString
        object["structuredContent"] = structured
        let text = String(decoding: try JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys]), as: UTF8.self)
        object["content"] = [["type": "text", "text": text]]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Removes unassigned entries from a declared resource list and rebuilds the text
    /// from what remains, so nothing about other resources reaches the bot.
    static func filter(_ result: Data, descriptor: ToolDescriptor, assignments: ToolAssignments) throws -> Data {
        guard let list = descriptor.resourceList else { return result }
        guard var object = try JSONSerialization.jsonObject(with: result) as? [String: Any] else {
            throw ToolProviderError("The \(descriptor.name) tool returned an invalid result.")
        }
        if object["isError"] as? Bool == true { return result }
        guard var structured = object["structuredContent"] as? [String: Any], let entries = structured[list.path] as? [[String: Any]] else {
            throw ToolProviderError("The \(descriptor.name) tool did not return its \(list.kind) list in a form \(ProductIdentity.current.name) can filter.")
        }
        let permitted = entries.filter { ($0["id"] as? String).flatMap { assignments.assigned($0, kind: list.kind) } != nil }
        structured = [list.path: permitted]
        object["structuredContent"] = structured
        let text = String(decoding: try JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys, .prettyPrinted]), as: UTF8.self)
        object["content"] = [["type": "text", "text": text]]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
