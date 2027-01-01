// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI

/// A request also appears in the owner's direct conversation when a guest asked for the tool.
/// Its original conversation ID need not match the copy, but the bot and message must.
extension LinkMessage {
    var requestedTool: LinkToolRequest? {
        guard let toolRequest, toolRequest.id == id, author == .bot(toolRequest.botID) else { return nil }
        return toolRequest
    }
}

/// Lives with this Hub, never in the saved conversation. The browser and the grant
/// outlive the card, even if the person switches chats while signing in.
@MainActor @Observable final class ToolCardSession {
    private struct Attempt {
        let request: LinkToolRequest
        let draft: LinkConnectionDraft
        let task: Task<Void, Never>
    }
    private var attempts: [UUID: Attempt] = [:]
    private var problems: [UUID: String] = [:]
    @ObservationIgnored private var abandoned: [UUID: LinkConnectionDraft] = [:]
    @ObservationIgnored private var cleanup: Task<Void, Error>?
    @ObservationIgnored private var cancelledPages: [UUID: Date] = [:]
    @ObservationIgnored private var catalogue: Task<[LinkToolPreset], Error>?
    @ObservationIgnored private var waiting: [UUID: AsyncThrowingStream<Void, Error>.Continuation] = [:]

    func icon(for id: String, load: @escaping @MainActor () async throws -> [LinkToolPreset]) async -> Data? {
        let task = catalogue ?? Task { try await load() }
        catalogue = task
        do { return try await task.value.first { $0.id == id }?.icon }
        catch { catalogue = nil; return nil }
    }

    func signingIn(_ id: UUID) -> Bool { attempts[id] != nil }
    func problem(_ id: UUID) -> String? { problems[id] }
    func clearProblem(_ id: UUID) { problems[id] = nil }

    func begin(_ action: ToolRequestAction, preset: LinkToolPreset) {
        let id = action.request.id
        guard attempts[id] == nil else { return }
        let chats = action.chats
        let draft = chats.newConnection(preset, id: UUID())
        problems[id] = nil
        let task = Task {
            let expiry = Task {
                try await Task.sleep(for: .seconds(max(0, action.request.expiresAt.timeIntervalSinceNow)))
                cancel(id)
            }
            defer {
                expiry.cancel()
                attempts[id] = nil
            }
            do {
                try await action.createAndGrant(draft)
            } catch {
                if !Task.isCancelled && !(error is CancellationError) { problems[id] = error.localizedDescription }
                abandoned[draft.id] = draft
                try? await discardAbandonedDrafts(in: chats)
                await chats.refreshToolCard(action.request, in: action.thread)
            }
        }
        attempts[id] = Attempt(request: action.request, draft: draft, task: task)
    }

    /// A cancelled sign-in can leave an unsigned account on an unreachable Hub.
    /// Join concurrent retries and keep the draft until a fresh read and any deletion
    /// have succeeded. Never delete a draft someone has since used or edited.
    func discardAbandonedDrafts(in chats: HubChats) async throws {
        if let cleanup { return try await cleanup.value }
        guard !abandoned.isEmpty else { return }
        let worker = Task {
            defer { cleanup = nil }
            while let (id, draft) = abandoned.first {
                try await chats.loadConnections()
                if let saved = chats.connections.first(where: { $0.id == id }),
                   saved.draft == draft, saved.botIDs.isEmpty, !saved.signedIn {
                    try await chats.deleteConnection(saved)
                }
                abandoned[id] = nil
            }
        }
        cleanup = worker
        try await worker.value
    }

    func cancel(_ id: UUID) {
        guard let attempt = attempts[id] else { return }
        attempt.task.cancel()
        if waiting[attempt.draft.id] != nil {
            cancelledPages = cancelledPages.filter { $0.value > Date() }
            cancelledPages[attempt.draft.id] = Date().addingTimeInterval(HubPairing.signInWait)
            SignInBrowser.cancel(attempt.draft.id)
        }
    }

    /// A new sign-in explicitly started in Settings must not inherit an earlier cancellation.
    func starting(_ id: UUID) { cancelledPages[id] = nil }

    func cancelledBeforeOpening(_ id: UUID) -> Bool {
        (cancelledPages.removeValue(forKey: id) ?? .distantPast) > Date()
    }

    func changed(_ message: LinkMessage) {
        guard let attempt = attempts[message.id], attempt.request != message.requestedTool else { return }
        problems[message.id] = nil
        cancel(message.id)
    }

    func ownersChanged(_ bots: [LinkBot]) {
        for (id, attempt) in attempts {
            if !bots.contains(where: { attempt.request.isOwned(by: $0) }) { cancel(id) }
        }
    }

    /// A browser callback alone does not mean the Hub is ready. Register before asking
    /// to sign in, since connectionsChanged can arrive before the reply.
    func signIn(_ connection: LinkConnection, start: () async throws -> Void) async throws {
        try Task.checkCancellation()
        let id = connection.id
        let (events, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        waiting[id] = completion
        let timeout = Task {
            try await Task.sleep(for: .seconds(HubPairing.signInWait))
            SignInBrowser.cancel(id)
            completion.finish(throwing: LinkError("Sign-in timed out. Try again."))
        }
        defer {
            timeout.cancel()
            waiting[id] = nil
        }
        try await start()
        for try await _ in events {
            try Task.checkCancellation()
            return
        }
        throw CancellationError()
    }

    func updated(_ connections: [LinkConnection]) {
        guard !waiting.isEmpty else { return }
        for connection in connections {
            guard let completion = waiting[connection.id] else { continue }
            if connection.signedIn {
                completion.yield(())
                completion.finish()
            } else if let problem = connection.problem {
                completion.finish(throwing: LinkError(problem))
            }
        }
    }

    func browserFailed(_ id: UUID, error: Error) -> Bool {
        guard let completion = waiting[id] else { return false }
        completion.finish(throwing: error)
        return true
    }
}

extension LinkToolRequest {
    func isOwned(by bot: LinkBot?) -> Bool {
        guard let bot else { return false }
        return bot.id == botID && bot.owner == nil && bot.archivedAt == nil
    }

    func validate(bot: LinkBot?, current: LinkToolRequest?, now: Date = Date()) throws {
        try Task.checkCancellation()
        guard isOwned(by: bot), current == self, state == .waiting, now < expiresAt else {
            throw LinkError("This request is no longer waiting for you.")
        }
    }

    func preset(in options: LinkToolRequestOptions) throws -> LinkToolPreset {
        guard let preset = options.preset, preset.id == catalogueID, options.setupHint == nil else {
            throw LinkError(options.setupHint ?? "This tool is no longer available. Check Tools on the Hub.")
        }
        return preset
    }

    func require(_ choice: LinkToolChoice, in options: LinkToolRequestOptions) throws {
        guard options.choices.contains(choice) else { throw LinkError("This account changed. Choose a connection again.") }
    }
}

struct ToolRequestCard: View {
    let chats: HubChats
    let thread: HubThread
    let request: LinkToolRequest
    @State private var icon: Data?
    @State private var options: LinkToolRequestOptions?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?
    @State private var choosing = false

    private var action: ToolRequestAction { ToolRequestAction(chats: chats, thread: thread, request: request) }
    private var owner: Bool { action.owner }
    private struct Scope: Equatable {
        let hub: ObjectIdentifier
        let request: LinkToolRequest
        let owner: Bool
        let connected: Bool
    }

    var body: some View {
        let session = chats.toolCards
        let signingIn = session.signingIn(request.id)
        VStack(alignment: .leading, spacing: 8) {
            ToolRequestMessage(request: request, isOwner: owner, ownerName: chats.agent(request.botID)?.owner,
                               connectionName: options?.connectionName, busy: work != nil || signingIn,
                               problem: problem ?? session.problem(request.id)) {
                if let icon, let image = DecodedImages.picture(icon) { Image(uiImage: image).resizable() }
                else { Image(systemName: "wrench.and.screwdriver").resizable() }
            } decide: { accepted in
                perform {
                    if accepted {
                        if let accounts = try await action.connect() {
                            options = accounts
                            choosing = true
                        }
                    } else { try await action.answer(nil) }
                }
            }
            if signingIn && owner && request.state == .waiting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Signing in…")
                    Button("Cancel") { session.cancel(request.id) }
                }
                .font(.subheadline)
            }
        }
        .popover(isPresented: $choosing) {
            if owner, let options {
                ViewThatFits(in: .vertical) {
                    accounts(options).fixedSize(horizontal: false, vertical: true)
                    ScrollView { accounts(options) }
                }
                .frame(width: 280)
                .presentationCompactAdaptation(.popover)
            }
        }
        .task(id: Scope(hub: ObjectIdentifier(chats), request: request, owner: owner, connected: chats.isConnected)) {
            reset()
            if owner && request.state == .connected {
                let detail = try? await action.loadOptions()
                if !Task.isCancelled && owner { options = detail }
            } else if owner && request.state == .waiting {
                try? await Task.sleep(for: .seconds(max(0, request.expiresAt.timeIntervalSinceNow)))
                if !Task.isCancelled { reset() }
            }
        }
        .task(id: chats.isConnected) {
            if request.state == .waiting, chats.isConnected, request.expiresAt > Date() {
                // A decision made on another device while this one was asleep may have
                // changed an older message that a normal tail refresh does not fetch.
                await chats.refreshToolCard(request, in: thread)
            }
        }
        .task(id: request.catalogueID) {
            let data = await chats.toolCards.icon(for: request.catalogueID, load: chats.toolCatalog)
            if !Task.isCancelled { icon = data }
        }
        .onChange(of: chats.connections) {
            if choosing { reset() }
        }
        .onDisappear { reset() }
    }

    private func accounts(_ options: LinkToolRequestOptions) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options.choices) { choice in
                Button {
                    choosing = false
                    perform { try await action.answer(choice) }
                } label: {
                    Text(verbatim: choice.name).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                Divider()
            }
            if let hint = options.setupHint {
                Text(verbatim: hint).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
            } else if let preset = options.preset {
                Button {
                    choosing = false
                    perform { try await action.addAccount(preset) }
                } label: {
                    HStack {
                        Text("Connect Another Account…")
                        Spacer()
                        Image(systemName: "plus")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 4)
    }

    private func reset() {
        work?.cancel()
        choosing = false
        problem = nil
        options = nil
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        problem = nil
        chats.toolCards.clearProblem(request.id)
        work = Task {
            defer { work = nil }
            do { try await action() }
            catch is CancellationError {}
            catch {
                guard !Task.isCancelled, owner else { return }
                problem = error.localizedDescription
                await chats.refreshToolCard(request, in: thread)
            }
        }
    }
}

/// Re-check the live bot, message and account after every trip to the Hub or browser.
@MainActor struct ToolRequestAction {
    let chats: HubChats
    let thread: HubThread
    let request: LinkToolRequest

    private var bot: LinkBot? { chats.agent(request.botID) }
    var owner: Bool { request.isOwned(by: bot) }

    private func validate() throws {
        let current = chats.messages(of: thread).first { $0.id == request.id }?.requestedTool
        try request.validate(bot: bot, current: current)
    }

    func loadOptions() async throws -> LinkToolRequestOptions {
        guard owner else { throw CancellationError() }
        let response = try await chats.pairing.request(.toolRequestOptions(botID: request.botID, requestID: request.id))
        try Task.checkCancellation()
        guard owner, case .toolRequestOptions(let choices) = response else { throw LinkError("Could not load connections.") }
        return choices
    }

    func connect() async throws -> LinkToolRequestOptions? {
        try validate()
        let result = try await loadOptions()
        try validate()
        if result.choices.isEmpty {
            try await startAccount(request.preset(in: result))
            return nil
        }
        return result
    }

    /// Unlike adding a tool from Settings, a request grants nothing before sign-in succeeds.
    func addAccount(_ preset: LinkToolPreset) async throws {
        try validate()
        let fresh = try await loadOptions()
        guard try request.preset(in: fresh) == preset else { throw LinkError("This tool changed. Try again.") }
        try await startAccount(preset)
    }

    private func startAccount(_ preset: LinkToolPreset) async throws {
        try validate()
        try await chats.toolCards.discardAbandonedDrafts(in: chats)
        try validate()
        guard chats.isConnected else { throw LinkError("Reconnect to the Hub to sign in.") }
        chats.toolCards.begin(self, preset: preset)
    }

    func createAndGrant(_ draft: LinkConnectionDraft) async throws {
        try validate()
        let saved = try await chats.saveConnection(draft)
        try validate()
        guard saved.id == draft.id, saved.draft.endpoint == draft.endpoint else { throw LinkError("This connection changed. Try again.") }
        if !saved.signedIn {
            try await chats.toolCards.signIn(saved) { try await chats.startSignIn(saved) }
        }
        try await answer(LinkToolChoice(id: saved.id, name: saved.draft.name))
    }

    func answer(_ choice: LinkToolChoice?) async throws {
        try validate()
        if let choice {
            let fresh = try await loadOptions()
            try request.require(choice, in: fresh)
            try validate()
        }
        let reply = try await chats.pairing.request(.answerToolRequest(botID: request.botID, requestID: request.id, connectionID: choice?.id))
        guard case .done = reply else { throw LinkError("The Hub did not confirm your answer.") }
        await chats.refreshToolCard(request, in: thread)
    }
}
