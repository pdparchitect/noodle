// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import NoodleCore
import NoodleHubClient
import NoodleRuntimeSettings
import NoodleSettingsUI
import SwiftUI

/// Only the owner's device looks up accounts. A transcript carries no account names.
struct ToolRequestCard: View {
    let request: ToolRequest
    @Environment(NoodleStore.self) private var store
    @State private var verifiedLocalID: UUID?
    @State private var options: LinkToolRequestOptions?
    @State private var choosing = false
    @State private var settingUp = false
    @State private var problem: String?
    @State private var work: Task<Void, Never>?
    private var signIns: ToolRequestSignIns { store.toolSignIns }

    private var mirror: HubMirror? { store.hubMirror(forAgent: request.botID) }
    private var settings: ToolConnectionsController { store.connectionsController }
    private var agent: AgentRecord? { store.agents.first { $0.id == request.botID && $0.archivedAt == nil } }
    private var owner: String? { mirror?.owner(ofAgent: request.botID) }
    private var isOwner: Bool {
        agent != nil && owner == nil && (mirror != nil || (store.runsHere(request.botID) && verifiedLocalID == request.id))
    }

    private struct Scope: Equatable {
        let request: ToolRequest
        let hub: ObjectIdentifier?
        let owner: String?
        let available: Bool
    }
    private var scope: Scope {
        Scope(request: request, hub: mirror.map(ObjectIdentifier.init), owner: owner,
              available: agent != nil && (mirror != nil || store.runsHere(request.botID)))
    }
    private var tool: ToolDefinition? { ToolCatalog.entries.first { $0.id == request.catalogueID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ToolRequestMessage(request: request.linkCard, isOwner: isOwner, ownerName: owner,
                               connectionName: options?.connectionName, busy: work != nil || signIns.running[request.id] != nil,
                               problem: problem ?? signIns.problems[request.id]) {
                if let tool { ToolCatalogIcon(tool: tool, size: 18) }
                else { Image(systemName: "wrench.and.screwdriver").resizable() }
            } decide: { accepted in
                perform {
                    if accepted { try await connect() }
                    else { try await answer(nil) }
                }
            }
            if let running = signIns.running[request.id], isOwner, request.state == .waiting {
                HStack {
                    if let signingIn = running.connection,
                       let record = settings.registry.connections.first(where: { $0.id == signingIn }),
                       case .signingIn(let stage) = settings.status(of: record), !stage.isEmpty {
                        Text(verbatim: stage)
                    } else { Text("Signing in…") }
                    Button("Cancel") { signIns.cancel(request.id) }
                }.font(.callout)
            }
        }
        .id(request.id)
        .popover(isPresented: $choosing) {
            if isOwner, let options {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(options.choices) { account in
                        Button(account.name) {
                            choosing = false
                            perform { try await answer(account) }
                        }
                    }
                    Divider()
                    if let hint = options.setupHint {
                        Text(verbatim: hint).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Button("Connect Another Account…") {
                            choosing = false
                            perform { try await addAccount() }
                        }
                    }
                }.buttonStyle(.plain).padding(12).frame(maxWidth: 280)
            }
        }
        .sheet(isPresented: $settingUp) {
            if isOwner, mirror == nil, let tool, case .connection(let configuration) = tool.configuration {
                PresetSetUpForm(tool: tool, configuration: configuration,
                                name: ToolCatalog.availableName(for: tool, existingNames: settings.registry.connections.map(\.name)),
                                onBack: { settingUp = false }) { name, values, secret in
                    try validate()
                    store.startLocalSignIn(request, tool: tool, configuration: configuration, name: name, values: values, secret: secret)
                    settingUp = false
                }.noodleSheetSizing()
            }
        }
        .task(id: scope) {
            reset()
            verifiedLocalID = nil
            guard scope.available, owner == nil else { return }
            if mirror == nil {
                // Missing mirror metadata is not evidence this Mac owns the bot.
                let local = await Task.detached { [repository = store.repository, request] in
                    try? repository.toolRequests(agentID: request.botID).first { $0.id == request.id }
                }.value
                guard !Task.isCancelled, local?.catalogueID == request.catalogueID else { return }
                verifiedLocalID = request.id
            }
            guard isOwner else { return }
            if request.state == .connected {
                let result = try? await loadOptions()
                if !Task.isCancelled && isOwner { options = result }
            } else if request.state == .waiting {
                try? await Task.sleep(for: .seconds(max(0, request.expiresAt.timeIntervalSinceNow)))
                if !Task.isCancelled { reset() }
            }
        }
        .onDisappear { reset() }
    }

    private func reset() {
        work?.cancel()
        options = nil
        problem = nil
        choosing = false
        settingUp = false
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard work == nil, signIns.running[request.id] == nil else { return }
        signIns.clearProblem(request.id)
        problem = nil
        work = Task {
            defer { work = nil }
            do { try await action() }
            catch is CancellationError {}
            catch {
                if !Task.isCancelled && isOwner { problem = error.localizedDescription }
            }
        }
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard isOwner, request.state == .waiting, Date() < request.expiresAt else {
            throw ToolConnectionError.message("This tool request is no longer waiting.")
        }
    }

    private func loadOptions() async throws -> LinkToolRequestOptions {
        guard isOwner else { throw CancellationError() }
        if let mirror { return try await mirror.toolOptions(request) }
        if request.state == .connected {
            let id = try store.repository.toolRequestConnectionID(agentID: request.botID, requestID: request.id)
            return .init(choices: [], connectionName: settings.registry.connections.first { $0.id == id && request.accepts($0) }?.name)
        }
        guard let tool else { throw ToolConnectionError.message("This tool is no longer available.") }
        try ToolRequest.requireAllowed(tool)
        try settings.reloadAssignments()
        await settings.readSignIns()
        return .init(choices: settings.requestChoices(request))
    }

    private func connect() async throws {
        let loaded = try await loadOptions()
        try validate()
        options = loaded
        if !loaded.choices.isEmpty { choosing = true }
        else if let hint = loaded.setupHint { problem = hint }
        else { try await addAccount() }
    }

    private func addAccount() async throws {
        try validate()
        if let mirror {
            guard let preset = options?.preset else { throw ToolConnectionError.message("This tool is no longer available.") }
            store.startHubSignIn(request, mirror: mirror, preset: preset)
        } else if let tool, case .connection(let configuration) = tool.configuration {
            if tool.needsSetUp { settingUp = true; return }
            store.startLocalSignIn(request, tool: tool, configuration: configuration)
        }
    }

    private func answer(_ account: LinkToolChoice?) async throws {
        try validate()
        if let account {
            guard try await loadOptions().choices.contains(account) else {
                throw ToolConnectionError.message("This connection changed. Choose an available account.")
            }
            try validate()
        }
        if let mirror {
            try await mirror.answer(request, connection: account?.id)
        } else if let agent {
            let result = try settings.answer(request, account: account, agent: agent, repository: store.repository)
            await store.deliverToolAnswer(result)
        }
    }
}

/// A browser sign-in belongs to the request, even while none of its cards are on screen.
@MainActor @Observable final class ToolRequestSignIns {
    struct Running {
        let connection: UUID?
        let task: Task<Void, Never>
    }
    private(set) var running: [UUID: Running] = [:]
    private(set) var problems: [UUID: String] = [:]

    func start(_ request: ToolRequest, connection: UUID? = nil, operation: @escaping @MainActor () async throws -> Void) {
        guard request.state == .waiting, request.expiresAt > Date(), running[request.id] == nil else { return }
        problems[request.id] = nil
        let task = Task {
            let deadline = Task {
                try await Task.sleep(for: .seconds(max(0, request.expiresAt.timeIntervalSinceNow)))
                self.cancel(request.id)
            }
            defer {
                deadline.cancel()
                running[request.id] = nil
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { problems[request.id] = error.localizedDescription }
            }
        }
        running[request.id] = Running(connection: connection, task: task)
    }

    func clearProblem(_ id: UUID) { problems[id] = nil }
    func cancel(_ id: UUID) { running[id]?.task.cancel() }

    func checkAnswers(in messages: [ChatMessage]) {
        guard !running.isEmpty || !problems.isEmpty else { return }
        for message in messages.reversed() {
            guard let card = message.toolRequest, card.state != .waiting else { continue }
            cancel(card.id)
            if problems[card.id] != nil { problems[card.id] = nil }
        }
    }
}

extension NoodleStore {
    func startLocalSignIn(_ request: ToolRequest, tool: ToolDefinition, configuration: ToolConnectionConfiguration,
                          name: String? = nil, values: [String: String] = [:], secret: ToolConnectionSecret? = nil) {
        let id = UUID()
        toolSignIns.start(request, connection: id) {
            let settings = self.connectionsController
            try await settings.withRequestAccount(tool, configuration: configuration, id: id, name: name, values: values) { record in
                try await settings.signInForRequest(record, secret: secret)
                try Task.checkCancellation()
                guard let agent = self.agents.first(where: { $0.id == request.botID && $0.archivedAt == nil }),
                      self.runsHere(agent.id), self.hubMirror(forAgent: agent.id) == nil else { throw CancellationError() }
                let answer = try settings.answer(request, account: .init(id: record.id, name: record.name),
                                                 agent: agent, repository: self.repository)
                await self.deliverToolAnswer(answer)
            }
        }
    }

    func startHubSignIn(_ request: ToolRequest, mirror: HubMirror, preset: LinkToolPreset) {
        toolSignIns.start(request) {
            let id = try await mirror.signInForRequest(request, preset: preset,
                                                       redirect: ToolConnectionsController.redirectURI(for: preset.endpoint))
            try Task.checkCancellation()
            guard self.hubMirror(forAgent: request.botID) === mirror,
                  try await mirror.toolOptions(request).choices.contains(where: { $0.id == id }) else {
                throw ToolConnectionError.message("This connection is no longer available.")
            }
            try Task.checkCancellation()
            try await mirror.answer(request, connection: id)
        }
    }
}

extension ToolRequest {
    var linkCard: LinkToolRequest {
        .init(id: id, botID: botID, conversationID: conversationID, catalogueID: catalogueID, name: name,
              summary: summary, iconName: iconName, reason: reason, createdAt: createdAt, expiresAt: expiresAt,
              state: .init(rawValue: state.rawValue) ?? .expired)
    }
}

extension ToolConnectionsController {
    func requestChoices(_ request: ToolRequest) -> [LinkToolChoice] {
        registry.connections.compactMap { record in
            guard request.accepts(record), status(of: record) == .connected else { return nil }
            return .init(id: record.id, name: record.name)
        }
    }

    func answer(_ request: ToolRequest, account: LinkToolChoice?, agent: AgentRecord,
                repository: WorkspaceRepository) throws -> ToolRequest {
        guard request.botID == agent.id else { throw ToolConnectionError.message("This request is for another bot.") }
        return try repository.answerToolRequest(agentID: agent.id, requestID: request.id, connectionID: account?.id) { current, id in
            try reloadAssignments()
            guard let record = registry.connections.first(where: { $0.id == id && $0.name == account?.name }),
                  current.accepts(record), status(of: record) == .connected else {
                throw ToolConnectionError.message("Choose a signed-in connection for this tool.")
            }
            try setAssigned(true, record, to: agent)
        }
    }
}
