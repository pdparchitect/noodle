// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public struct ToolRequest: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case waiting, connected, declined, withdrawn, expired }

    public var rowPreview: String {
        state == .waiting && expiresAt > Date() ? "Wants to Use \(name)" : "Asked to use \(name)"
    }

    public var outcomeNote: String {
        switch state {
        case .connected: return "You were given \(name). Continue the task that needed it."
        case .declined: return "You were not given \(name). Do not ask again unless your person asks you to."
        case .expired: return "Your request for \(name) expired."
        case .withdrawn: return "You withdrew your request for \(name)."
        case .waiting: return "Waiting for a decision on \(name)."
        }
    }

    public let id: UUID
    public let botID: UUID
    public let conversationID: UUID
    public let catalogueID: String
    public let name: String
    public let summary: String
    public let iconName: String
    public let reason: String
    public let createdAt: Date
    public let expiresAt: Date
    public internal(set) var state: State

    public init(id: UUID, botID: UUID, conversationID: UUID, catalogueID: String, name: String, summary: String,
                iconName: String, reason: String, createdAt: Date, expiresAt: Date, state: State) {
        self.id = id
        self.botID = botID
        self.conversationID = conversationID
        self.catalogueID = catalogueID
        self.name = name
        self.summary = summary
        self.iconName = iconName
        self.reason = reason
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = state
    }
}

/// Stored beside the agent configuration, outside the workspace and the conversation.
private struct ToolDecision: Codable, Equatable {
    var request: ToolRequest
    var ownerCopy: UUID?
    var answeredAt: Date?
    var connectionID: UUID?
    var pendingNotice: Bool = false

    mutating func finish(_ state: ToolRequest.State, at now: Date, connection: UUID? = nil) {
        request.state = state
        answeredAt = now
        connectionID = connection
        pendingNotice = true
    }
}

extension ToolRequest {
    public static func requireAllowed(_ tool: ToolDefinition) throws {
        let configuration = switch tool.configuration {
        case .connection(let connection): connection
        }
        guard Organisation.allows(.toolConnections),
              Organisation.allows(.toolConnection(catalogueID: tool.id, endpoint: configuration.endpoint)) else {
            throw ToolConnectionError.message("Your organisation does not allow this tool.")
        }
    }

    public func accepts(_ connection: ToolConnection) -> Bool {
        Organisation.allows(.toolConnections) && Organisation.allows(Organisation.action(for: connection))
            && ToolCatalog.definition(for: connection)?.id == catalogueID
    }
}

extension WorkspaceRepository {
    private func decisionsURL(_ agentID: UUID) -> URL {
        storage(for: agentID).package.appendingPathComponent("tool-requests.json")
    }

    private func withDecisions<T>(_ agentID: UUID, now: Date, _ body: (inout [ToolDecision]) throws -> T) throws -> T {
        let url = decisionsURL(agentID)
        return try withRepositoryLock(url.appendingPathExtension("lock")) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let original = try FileManager.default.fileExists(atPath: url.path)
                ? decoder.decode([ToolDecision].self, from: Data(contentsOf: url)) : []
            var rows = original
            let assigned = rows.contains { $0.request.state == .waiting }
                ? try ToolConnectionRegistry.load(root: rootURL).assigned(to: agentID) : []
            for i in rows.indices where rows[i].request.state == .waiting {
                if now >= rows[i].request.expiresAt {
                    rows[i].finish(.expired, at: now)
                } else if let connection = assigned.first(where: rows[i].request.accepts) {
                    rows[i].finish(.connected, at: now, connection: connection.id)
                }
            }
            let result = Result { try body(&rows) }
            if rows != original {
                try write(rows, to: url)
                for i in original.indices where original[i].request != rows[i].request {
                    let row = rows[i]
                    try updateToolRequestCard(row.request, in: row.request.conversationID)
                    if let copy = row.ownerCopy { try updateToolRequestCard(row.request, in: copy) }
                }
            }
            return try result.get()
        }
    }

    public func requestTool(agentID: UUID, name: String, reason: String, conversationID: UUID? = nil,
                            userRequested: Bool = false, now: Date = Date()) throws -> ToolRequest {
        let reason = reason.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !reason.isEmpty, reason.count <= 240 else { throw ToolConnectionError.message("Give a short reason of up to 240 characters.") }
        guard let tool = ToolCatalog.entries.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ToolConnectionError.message("Choose a tool from --list-tool-catalogue.")
        }
        try ToolRequest.requireAllowed(tool)
        let conversations = try loadConversations()
        guard let direct = conversations.first(where: { $0.kind == .direct && $0.participantIDs == [agentID] && $0.guest == nil }),
              let target = conversations.first(where: { $0.id == (conversationID ?? direct.id) && $0.participantIDs.contains(agentID) }) else {
            throw ToolConnectionError.message("Choose a conversation you belong to.")
        }
        return try withDecisions(agentID, now: now) { rows in
            let previous = rows.last { $0.request.catalogueID == tool.id }
            if let previous, previous.request.state == .waiting { return previous.request }
            let request = ToolRequest(id: UUID(), botID: agentID, conversationID: target.id, catalogueID: tool.id,
                                      name: tool.name, summary: tool.summary, iconName: tool.iconName, reason: reason,
                                      createdAt: now, expiresAt: now.addingTimeInterval(86400), state: .waiting)
            if try ToolConnectionRegistry.load(root: rootURL).assigned(to: agentID).contains(where: request.accepts) {
                throw ToolConnectionError.message("You already have \(tool.name). Use it without asking again.")
            }
            if !userRequested, rows.contains(where: {
                $0.request.catalogueID == tool.id && $0.request.state == .declined
                    && now.timeIntervalSince($0.answeredAt ?? $0.request.createdAt) < 86400
            }) {
                throw ToolConnectionError.message("Your person chose Not Now. Wait 24 hours. Use --user-requested only if they ask again.")
            }
            guard rows.lazy.filter({ $0.request.state == .waiting }).prefix(3).count < 3 else {
                throw ToolConnectionError.message("You already have three waiting tool requests. Wait for an answer or withdraw one you no longer need.")
            }
            let body = "Please connect \(tool.name). \(reason)"
            let copy = target.guest == nil ? nil : direct.id
            for destination in [target.id] + [copy].compactMap({ $0 }) {
                _ = try sendAgentMessage(agentID: agentID, conversationID: destination, body: body,
                                         toolRequest: request, id: request.id, now: now)
            }
            rows.append(ToolDecision(request: request, ownerCopy: copy))
            return request
        }
    }

    public func toolRequests(agentID: UUID, now: Date = Date()) throws -> [ToolRequest] {
        try withDecisions(agentID, now: now) { $0.map(\.request) }
    }

    public func toolRequestConnectionID(agentID: UUID, requestID: UUID) throws -> UUID? {
        try withDecisions(agentID, now: Date()) { $0.first { $0.request.id == requestID }?.connectionID }
    }

    /// Run outside the assignment callback. Returns each automatic change once, including withdrawals
    /// for refreshing cards. Wake on connection or expiry. An explicit answer is returned to its caller.
    public func reconcileToolRequests(agentID: UUID, now: Date = Date()) throws -> [ToolRequest] {
        guard FileManager.default.fileExists(atPath: decisionsURL(agentID).path) else { return [] }
        return try withDecisions(agentID, now: now) { rows in
            let notices = rows.filter(\.pendingNotice).map(\.request)
            for i in rows.indices { rows[i].pendingNotice = false }
            return notices
        }
    }

    public func withdrawToolRequest(agentID: UUID, requestID: UUID, now: Date = Date()) throws -> ToolRequest {
        try withDecisions(agentID, now: now) { rows in
            guard let i = rows.firstIndex(where: { $0.request.id == requestID && $0.request.state == .waiting }) else {
                throw ToolConnectionError.message("No such waiting tool request.")
            }
            rows[i].finish(.withdrawn, at: now)
            return rows[i].request
        }
    }

    /// The owner's assignment callback must check its live sign-in and assign only this bot.
    /// It runs under the bot's request lock, so defer any reconciliation until after this call.
    @discardableResult
    public func answerToolRequest(agentID: UUID, requestID: UUID, connectionID: UUID?, now: Date = Date(),
                                  assign: (ToolRequest, UUID) throws -> Void) throws -> ToolRequest {
        try withDecisions(agentID, now: now) { rows in
            guard let i = rows.firstIndex(where: { $0.request.id == requestID && $0.request.state == .waiting }),
                  try loadAgents().contains(where: { $0.id == agentID && $0.archivedAt == nil }) else {
                throw ToolConnectionError.message("This tool request is no longer waiting.")
            }
            if let connectionID {
                let request = rows[i].request
                guard let tool = ToolCatalog.entries.first(where: { $0.id == request.catalogueID }) else {
                    throw ToolConnectionError.message("This tool is no longer available.")
                }
                try ToolRequest.requireAllowed(tool)
                guard let connection = try ToolConnectionRegistry.load(root: rootURL).connections.first(where: { $0.id == connectionID }),
                      request.accepts(connection) else { throw ToolConnectionError.message("Choose an available connection for this tool.") }
                try assign(request, connectionID)
                rows[i].finish(.connected, at: now, connection: connectionID)
            } else {
                rows[i].finish(.declined, at: now)
            }
            rows[i].pendingNotice = false // The caller delivers this answer directly.
            return rows[i].request
        }
    }
}
